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
    try await transcribe(audioURL: audioURL, samples: nil)
  }

  func transcribe(_ capture: CompletedRecordingCapture) async throws -> TranscriptionResult {
    try await transcribe(audioURL: capture.audioURL, samples: capture.audioSamples)
  }

  private func transcribe(audioURL: URL, samples: [Float]?) async throws -> TranscriptionResult {
    try await initialize()

    guard let loadedModel else {
      throw TranscriptionError.modelNotLoaded
    }

    let startTime = Date()

    var decoderState = try TdtDecoderState(decoderLayers: loadedModel.models.version.decoderLayers)
    let result: ASRResult
    if let samples {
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
      language: "en",
      duration: processingTime,
      model: "parakeet-ultra"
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
