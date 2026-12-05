@preconcurrency import FluidAudio
import Foundation

@testable import ParaDict

final class TestEventLog: @unchecked Sendable {
  private let lock = NSLock()
  private var storedEvents: [String] = []

  var events: [String] {
    lock.withLock { storedEvents }
  }

  func append(_ event: String) {
    lock.withLock { storedEvents.append(event) }
  }
}

@MainActor
final class TestToastPresenter: ToastPresenting, @unchecked Sendable {
  struct PresentedMessage {
    let toast: ToastMessage
    let anchor: ToastWindowController.Anchor
  }

  private(set) var messages: [PresentedMessage] = []
  private(set) var errors: [(title: String, message: String?)] = []

  func show(_ toast: ToastMessage, anchor: ToastWindowController.Anchor) {
    messages.append(PresentedMessage(toast: toast, anchor: anchor))
    if toast.type == .error {
      errors.append((toast.title, toast.message))
    }
  }

  func showError(title: String, message: String?) {
    errors.append((title, message))
  }
}

@MainActor
final class TestTranscriptionProvider: TranscriptionProviding, @unchecked Sendable {
  var isInitialized = true
  var initializeError: Error?
  var result = TranscriptionResult(
    text: "",
    segments: [],
    language: "en",
    duration: 0,
    model: "fake"
  )
  var error: Error?
  var modelsError: Error?
  private(set) var initializeCallCount = 0

  func initialize() async throws {
    initializeCallCount += 1
    if let initializeError {
      throw initializeError
    }
    isInitialized = true
  }

  func models() async throws -> AsrModels {
    if let modelsError {
      throw modelsError
    }
    fatalError("Set modelsError or use a specialized models provider for successful model access")
  }

  func transcribe(audioURL: URL) async throws -> TranscriptionResult {
    if let error {
      throw error
    }
    return result
  }
}

@MainActor
final class TestRecordingPersistence: RecordingHistoryWriting, @unchecked Sendable {
  var completedSaveError: Error?
  var failedSaveError: Error?
  var onCompletedSave: (() -> Void)?
  private(set) var completedRecordings: [Recording] = []
  private(set) var failedRecordings: [Recording] = []
  private(set) var discardedAudioURLs: [URL] = []

  func saveCompletedRecording(_ recording: Recording) async -> RecordingSaveOutcome {
    onCompletedSave?()
    if let completedSaveError {
      return .failed(completedSaveError.localizedDescription)
    }
    completedRecordings.append(recording)
    return .saved
  }

  func saveFailedRecording(_ recording: Recording) async throws {
    if let failedSaveError {
      throw failedSaveError
    }
    failedRecordings.append(recording)
  }

  func discardCapture(at audioURL: URL) async {
    discardedAudioURLs.append(audioURL)
  }
}

final class TestPasteboardWriter: PasteboardWriting, @unchecked Sendable {
  private(set) var copiedTexts: [String] = []
  var delivery: TranscriptDelivery = .dispatched

  func captureDestination() -> PasteDestination? { nil }

  func copy(_ text: String) -> Bool {
    copiedTexts.append(text)
    return true
  }

  func copyAndPaste(
    _ text: String, to destination: PasteDestination?, latency: DictationLatency?
  ) -> TranscriptDelivery {
    if delivery == .dispatched { copiedTexts.append(text) }
    return delivery
  }
}

@MainActor
final class TestCleanupProvider: TranscriptCleanupProviding, @unchecked Sendable {
  var supportedLanguages: Set<String> = ["en"]
  var result: TranscriptCleanupResult = .unavailable
  private(set) var receivedTexts: [String] = []

  func cleanup(_ text: String) async -> TranscriptCleanupResult {
    receivedTexts.append(text)
    return result
  }
}

@MainActor
final class TestRecordingFeedbackPresenter: RecordingFeedbackPresenting, @unchecked Sendable {
  private(set) var feedback: [RecordingFeedback] = []
  private(set) var clearOverlayStatusCallCount = 0

  func present(_ feedback: RecordingFeedback) {
    self.feedback.append(feedback)
  }

  func clearOverlayStatus() {
    clearOverlayStatusCallCount += 1
  }
}
