import Foundation

enum RecordingTranscriptionOutcome: Equatable, Sendable {
  case recognized(delivery: TranscriptDelivery, saving: RecordingSaveOutcome)
  case empty
  case recognitionFailed(String)
  case superseded
}

@MainActor
final class RecordingTranscriptionWorkflow: Sendable {
  private let provider: TranscriptionProviding
  private let recordingHistory: RecordingHistoryWriting
  private let pasteboardWriter: PasteboardWriting
  private let cleanupProvider: (any TranscriptCleanupProviding)?

  init(
    provider: TranscriptionProviding,
    recordingHistory: RecordingHistoryWriting,
    pasteboardWriter: PasteboardWriting,
    cleanupProvider: (any TranscriptCleanupProviding)? = nil
  ) {
    self.provider = provider
    self.recordingHistory = recordingHistory
    self.pasteboardWriter = pasteboardWriter
    self.cleanupProvider = cleanupProvider
  }

  func process(
    _ capture: CompletedRecordingCapture,
    shouldContinue: () -> Bool = { true },
    onDelivery: (String, TranscriptDelivery) -> Void = { _, _ in }
  ) async -> RecordingTranscriptionOutcome {
    guard shouldContinue() else { return .superseded }
    let result: TranscriptionResult
    do {
      result = try await provider.transcribe(capture)
    } catch {
      guard shouldContinue() else { return .superseded }
      try? await recordingHistory.saveFailedRecording(
        Recording.failed(
          id: capture.recordingId,
          duration: capture.duration,
          sampleRate: capture.sampleRate,
          inputDeviceName: capture.inputDeviceName
        ))
      return .recognitionFailed(error.localizedDescription)
    }
    guard shouldContinue() else { return .superseded }
    capture.latency?.mark(.transcriptionFinished)

    guard !result.text.isEmpty else {
      await recordingHistory.discardCapture(at: capture.audioURL)
      return .empty
    }

    let finalResult = await applyingCleanup(to: result)
    guard shouldContinue() else { return .superseded }
    capture.latency?.mark(.cleanupFinished)

    guard !finalResult.text.isEmpty else {
      await recordingHistory.discardCapture(at: capture.audioURL)
      return .empty
    }

    let delivery = pasteboardWriter.copyAndPaste(
      finalResult.text, to: capture.pasteDestination, latency: capture.latency)
    onDelivery(finalResult.text, delivery)

    let recording = Recording.completed(
      id: capture.recordingId,
      audioURL: capture.audioURL,
      transcriptionResult: finalResult,
      duration: capture.duration,
      sampleRate: capture.sampleRate,
      inputDeviceName: capture.inputDeviceName
    )

    let saving = await recordingHistory.saveCompletedRecording(recording)
    return .recognized(delivery: delivery, saving: saving)
  }

  /// Runs the transcript through the cleanup model when one is available;
  /// keeps the raw text if cleanup is disabled, not ready, or fails.
  private func applyingCleanup(to result: TranscriptionResult) async -> TranscriptionResult {
    guard let cleanupProvider, let language = result.language,
      cleanupProvider.supportedLanguages.contains(language)
    else { return result }

    let cleanedText: String
    switch await cleanupProvider.cleanup(result.text) {
    case .removedFiller:
      cleanedText = ""
    case .cleaned(let text) where text.contains(where: { $0.isLetter || $0.isNumber }):
      cleanedText = text
    case .unavailable, .cleaned:
      return result
    }
    guard cleanedText != result.text else { return result }

    return TranscriptionResult(
      text: cleanedText,
      rawText: result.text,
      segments: result.segments,
      language: result.language,
      duration: result.duration,
      model: result.model
    )
  }
}
