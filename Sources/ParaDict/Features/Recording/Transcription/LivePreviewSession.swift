import FluidAudio
import Foundation

/// Wraps `AsyncStream.Continuation` so it can be stored in the actor and
/// yielded to from `nonisolated` callers. `Continuation` is internally
/// thread-safe by design.
private struct StreamingChunkSource: Sendable {
  let stream: AsyncStream<Data>
  private let continuation: AsyncStream<Data>.Continuation

  init() {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Data.self,
      bufferingPolicy: .bufferingNewest(32)
    )
    self.stream = stream
    self.continuation = continuation
  }

  func send(_ data: Data) {
    continuation.yield(data)
  }

  func finish() {
    continuation.finish()
  }
}

protocol LivePreviewClock: Sendable {
  func wait(for interval: TimeInterval) async throws
}

struct LivePreviewPassResult: Sendable {
  let text: String
  let words: [StreamingWord]
  let confidence: Float
}

typealias LivePreviewTranscriptionPass =
  @Sendable (
    _ samples: [Float],
    _ sampleRate: Double,
    _ timeOffset: TimeInterval
  ) async throws -> LivePreviewPassResult

private struct SystemLivePreviewClock: LivePreviewClock {
  func wait(for interval: TimeInterval) async throws {
    try await Task.sleep(for: .seconds(interval))
  }
}

actor LivePreviewSession {
  private static let previewSampleRate = 16_000.0
  private let chunkSource = StreamingChunkSource()
  private let agreementConfig = StreamingAgreementConfig()
  private let wordConverter = StreamingTokenWordConverter()
  private let clock: LivePreviewClock
  private var agreementEngine: StreamingAgreementEngine

  private var transcriptionPass: LivePreviewTranscriptionPass?
  private var chunkPumpTask: Task<Void, Never>?
  private var transcriptionTask: Task<Void, Never>?
  private var lastPassStartedAt: ContinuousClock.Instant?
  private var audioBuffer = StreamingAudioBuffer()
  private var onPreviewUpdate: (@MainActor (StreamingPreviewUpdate) -> Void)?
  private var inputClosed = false

  init(
    clock: LivePreviewClock = SystemLivePreviewClock(),
    transcriptionPass: LivePreviewTranscriptionPass? = nil
  ) {
    self.clock = clock
    self.transcriptionPass = transcriptionPass
    agreementEngine = StreamingAgreementEngine(config: agreementConfig)
  }

  nonisolated func send(_ data: Data) {
    chunkSource.send(data)
  }

  func accept(_ data: Data) {
    append(chunk: data)
  }

  func start(
    models: AsrModels,
    inputSampleRate: Double,
    onPreviewUpdate: @escaping @MainActor (StreamingPreviewUpdate) -> Void
  ) {
    guard !Task.isCancelled, !inputClosed else { return }
    let manager = AsrManager(models: models)
    let decoderLayerCount = models.version.decoderLayers

    let wordConverter = self.wordConverter
    transcriptionPass = { samples, _, timeOffset in
      // The preview buffer supplies 16 kHz mono samples.
      var decoderState = try TdtDecoderState(decoderLayers: decoderLayerCount)
      let result = try await manager.transcribe(samples, decoderState: &decoderState)
      let words = wordConverter.words(from: result.tokenTimings ?? [], timeOffset: timeOffset)
      return LivePreviewPassResult(
        text: result.text,
        words: words,
        confidence: result.confidence
      )
    }
    begin(inputSampleRate: inputSampleRate, onPreviewUpdate: onPreviewUpdate)
  }

  func startPrepared(
    inputSampleRate: Double,
    onPreviewUpdate: @escaping @MainActor (StreamingPreviewUpdate) -> Void
  ) {
    precondition(transcriptionPass != nil, "A prepared transcription pass is required")
    begin(inputSampleRate: inputSampleRate, onPreviewUpdate: onPreviewUpdate)
  }

  private func begin(
    inputSampleRate: Double,
    onPreviewUpdate: @escaping @MainActor (StreamingPreviewUpdate) -> Void
  ) {
    self.onPreviewUpdate = onPreviewUpdate
    self.audioBuffer.reset(
      inputSampleRate: inputSampleRate,
      outputSampleRate: Self.previewSampleRate
    )
    lastPassStartedAt = nil
    agreementEngine.reset()

    chunkPumpTask = Task { [chunkSource] in
      for await chunk in chunkSource.stream {
        self.append(chunk: chunk)
      }
    }

  }

  func cancel() async {
    inputClosed = true
    stopPreview()
    chunkSource.finish()
    chunkPumpTask?.cancel()
    chunkPumpTask = nil
    audioBuffer.reset()
    agreementEngine.reset()
    transcriptionPass = nil
  }

  func stopPreview() {
    transcriptionTask?.cancel()
    transcriptionTask = nil
    onPreviewUpdate = nil
  }

  func finishInput(expectedFrameCount: Int?) async -> StreamingCaptureAudio? {
    inputClosed = true
    stopPreview()
    chunkSource.finish()
    defer {
      chunkPumpTask = nil
      audioBuffer.reset()
      agreementEngine.reset()
      transcriptionPass = nil
    }
    guard let expectedFrameCount, let chunkPumpTask else {
      chunkPumpTask?.cancel()
      return nil
    }
    // The writer's frame count verifies that the bounded preview stream never dropped a chunk.
    await chunkPumpTask.value
    guard audioBuffer.finishInput(expectedFrameCount: expectedFrameCount) else { return nil }
    return StreamingCaptureAudio(
      completeSamples: audioBuffer.completeRecording,
      tail: ConfirmedTranscriptionTail.make(
        confirmedWords: agreementEngine.confirmedWords, buffer: audioBuffer,
        sampleRate: Self.previewSampleRate)
    )
  }

  private func append(chunk: Data) {
    audioBuffer.append(chunk: chunk)
    schedulePreviewIfReady()
  }

  private var seekTime: Double {
    agreementEngine.hypothesisStartTime > 0
      ? agreementEngine.hypothesisStartTime : agreementEngine.confirmedEndTime
  }

  private func schedulePreviewIfReady() {
    guard
      transcriptionTask == nil, onPreviewUpdate != nil,
      audioBuffer.hasEnoughAudioToProcess(
        inputSampleRate: Self.previewSampleRate,
        minNewAudioSeconds: 0.5
      ),
      audioBuffer.sampleCount(startingAt: seekTime, sampleRate: Self.previewSampleRate)
        >= Int(Self.previewSampleRate)
    else { return }

    let remainingSeconds: TimeInterval
    if let lastPassStartedAt {
      let elapsed = lastPassStartedAt.duration(to: .now).components
      remainingSeconds =
        agreementConfig.transcribeIntervalSeconds
        - Double(elapsed.seconds) - Double(elapsed.attoseconds) / 1e18
    } else {
      remainingSeconds = 0
    }

    transcriptionTask = Task {
      if remainingSeconds > 0 {
        do { try await clock.wait(for: remainingSeconds) } catch {
          if !Task.isCancelled { transcriptionTask = nil }
          return
        }
      }
      guard !Task.isCancelled else { return }
      lastPassStartedAt = .now
      await runTranscriptionPass()
      guard !Task.isCancelled else { return }
      transcriptionTask = nil
      schedulePreviewIfReady()
    }
  }

  private func runTranscriptionPass() async {
    guard let transcriptionPass else { return }
    let absoluteSampleCount = audioBuffer.absoluteSampleCount
    guard
      let window = audioBuffer.transcriptionWindow(
        startingAt: seekTime,
        inputSampleRate: Self.previewSampleRate,
        trailingSilenceSeconds: agreementConfig.trailingSilenceSeconds
      )
    else {
      return
    }

    do {
      let result = try await transcriptionPass(
        window.samples,
        Self.previewSampleRate,
        window.timeOffset
      )
      guard !Task.isCancelled else { return }
      audioBuffer.markProcessed(upTo: absoluteSampleCount)

      guard !result.words.isEmpty else {
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
          await onPreviewUpdate?(.partial(text))
        }
        return
      }

      let agreementResult = agreementEngine.process(
        words: result.words,
        confidence: result.confidence
      )
      if !agreementResult.newlyConfirmedText.isEmpty {
        await onPreviewUpdate?(.committed(agreementResult.newlyConfirmedText))
      }
      guard !Task.isCancelled else { return }
      if !agreementResult.fullText.isEmpty {
        await onPreviewUpdate?(.partial(agreementResult.fullText))
      }
      guard !Task.isCancelled else { return }

      let trimTime =
        ConfirmedTranscriptionTail.overlapStart(for: agreementEngine.confirmedWords) ?? 0
      let trimSample = Int(trimTime * Self.previewSampleRate)
      audioBuffer.trim(beforeAbsoluteSample: trimSample)
    } catch {
      // Keep recording alive; preview can recover on the next pass.
    }
  }
}
