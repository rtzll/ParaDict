import FluidAudio
import Foundation

@MainActor
final class ParakeetProvider {
  private var loadedModel: (models: AsrModels, manager: AsrManager)?
  private var initializationTask: Task<Void, Error>?

  var isInitialized: Bool { loadedModel != nil }

  func unload() {
    initializationTask?.cancel()
    initializationTask = nil
    loadedModel = nil
  }

  func initialize() async throws {
    if isInitialized { return }

    if let existing = initializationTask {
      try await existing.value
      return
    }

    let task = Task<Void, Error> {
      defer {
        // Unload clears the task before a new load can start.
        if !Task.isCancelled { initializationTask = nil }
      }

      try Task.checkCancellation()
      let models = try await AsrModels.downloadAndLoad(version: .ultra)
      try Task.checkCancellation()
      loadedModel = (models, AsrManager(models: models))
    }
    initializationTask = task

    try await task.value
  }

  func transcribe(audioURL: URL) async throws -> TranscriptionResult {
    try await transcribe(audioURL: audioURL, streamedAudio: nil, latency: nil)
  }

  func transcribe(_ capture: CompletedRecordingCapture) async throws -> TranscriptionResult {
    try await transcribe(
      audioURL: capture.audioURL, streamedAudio: capture.streamedAudio, latency: capture.latency)
  }

  private func transcribe(
    audioURL: URL, streamedAudio: StreamingCaptureAudio?, latency: DictationLatency?
  ) async throws -> TranscriptionResult {
    try await initialize()

    guard let loadedModel else {
      throw TranscriptionError.modelNotLoaded
    }

    let startTime = Date()

    if let tail = streamedAudio?.tail {
      if let segment = await transcribeTail(
        tail, models: loadedModel.models, manager: loadedModel.manager)
      {
        try Task.checkCancellation()
        latency?.mark(.tailAccepted)
        return TranscriptionResult(
          text: segment.text, segments: [segment],
          language: TranscriptLanguage.detect(in: segment.text),
          duration: Date().timeIntervalSince(startTime), model: "parakeet-ultra"
        )
      }
      try Task.checkCancellation()
      latency?.mark(.tailRejected)
    }

    var decoderState = try TdtDecoderState(decoderLayers: loadedModel.models.version.decoderLayers)
    let result: ASRResult
    if let samples = streamedAudio?.completeSamples {
      do {
        result = try await loadedModel.manager.transcribe(samples, decoderState: &decoderState)
      } catch {
        try Task.checkCancellation()
        decoderState = try TdtDecoderState(decoderLayers: loadedModel.models.version.decoderLayers)
        result = try await loadedModel.manager.transcribe(audioURL, decoderState: &decoderState)
      }
    } else {
      result = try await loadedModel.manager.transcribe(audioURL, decoderState: &decoderState)
    }
    let processingTime = Date().timeIntervalSince(startTime)

    let segments = convertToSegments(result)

    return TranscriptionResult(
      text: result.text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines),
      segments: segments,
      language: TranscriptLanguage.detect(in: result.text),
      duration: processingTime,
      model: "parakeet-ultra"
    )
  }

  private func transcribeTail(
    _ tail: ConfirmedTranscriptionTail, models: AsrModels, manager: AsrManager
  ) async -> TranscriptionSegment? {
    guard
      var state = try? TdtDecoderState(decoderLayers: models.version.decoderLayers),
      let result = try? await manager.transcribe(tail.window.samples, decoderState: &state)
    else { return nil }
    let recognized = StreamingTokenWordConverter().words(
      from: result.tokenTimings ?? [], timeOffset: tail.window.timeOffset)
    guard
      recognized.map(\.text).joined(separator: " ")
        == result.text.trimmingCharacters(in: .whitespacesAndNewlines),
      let words = tail.joining(recognized), let first = words.first, let last = words.last
    else { return nil }
    return TranscriptionSegment(
      start: first.startTime, end: last.endTime, text: words.map(\.text).joined(separator: " "),
      words: words.map {
        WordTiming(word: $0.text, start: $0.startTime, end: $0.endTime, probability: $0.confidence)
      }
    )
  }

  func models() async throws -> AsrModels {
    try await initialize()

    guard let loadedModel else {
      throw TranscriptionError.modelNotLoaded
    }

    return loadedModel.models
  }

  private func convertToSegments(_ result: ASRResult) -> [TranscriptionSegment] {
    guard let tokenTimings = result.tokenTimings, !tokenTimings.isEmpty else {
      return [
        TranscriptionSegment(
          start: 0,
          end: result.duration,
          text: result.text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines),
          words: nil
        )
      ]
    }

    var words: [WordTiming] = []
    var currentWord = ""
    var wordStart: TimeInterval = 0
    var wordEnd: TimeInterval = 0
    var wordConfidences: [Float] = []

    for timing in tokenTimings {
      let token = timing.token
      let startsNewWord =
        token.hasPrefix(" ") || token.hasPrefix("▁") || (words.isEmpty && currentWord.isEmpty)

      if startsNewWord && !currentWord.isEmpty {
        let avgConfidence =
          wordConfidences.isEmpty
          ? 1.0 : wordConfidences.reduce(0, +) / Float(wordConfidences.count)
        words.append(
          WordTiming(
            word: currentWord,
            start: wordStart,
            end: wordEnd,
            probability: avgConfidence
          ))
        currentWord = ""
        wordConfidences = []
      }

      let cleanToken = token.trimmingCharacters(in: CharacterSet(charactersIn: " ▁"))
      if currentWord.isEmpty {
        wordStart = timing.startTime
      }
      currentWord += cleanToken
      wordEnd = timing.endTime
      wordConfidences.append(timing.confidence)
    }

    if !currentWord.isEmpty {
      let avgConfidence =
        wordConfidences.isEmpty ? 1.0 : wordConfidences.reduce(0, +) / Float(wordConfidences.count)
      words.append(
        WordTiming(
          word: currentWord,
          start: wordStart,
          end: wordEnd,
          probability: avgConfidence
        ))
    }

    guard !words.isEmpty else { return [] }

    let segment = TranscriptionSegment(
      start: words.first?.start ?? 0,
      end: words.last?.end ?? result.duration,
      text: result.text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines),
      words: words
    )

    return [segment]
  }
}

enum TranscriptionError: LocalizedError {
  case modelNotLoaded

  var errorDescription: String? {
    switch self {
    case .modelNotLoaded: return "Transcription model not loaded"
    }
  }
}
