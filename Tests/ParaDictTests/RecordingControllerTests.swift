@preconcurrency import FluidAudio
import Foundation
import Testing

@testable import ParaDict

@MainActor
struct RecordingControllerTests {
  @Test func usesInjectedConcreteDependencies() {
    let transcription = TestTranscriptionProvider()
    let recorder = AudioRecorder()
    let deviceManager = AudioDeviceManager()
    let controller = RecordingController(
      recorder: recorder,
      deviceManager: deviceManager,
      transcriptionProvider: transcription,
      recordingHistory: TestRecordingPersistence(),
      pasteboardWriter: TestPasteboardWriter()
    )

    #expect(controller.recorder === recorder)
    #expect(controller.deviceManager === deviceManager)
  }

  @Test func startRecordingWhenModelIsNotReadyShowsError() async {
    let toast = TestToastPresenter()
    let transcription = TestTranscriptionProvider()
    transcription.isInitialized = false
    let controller = makeController(toast: toast, transcriptionProvider: transcription)

    controller.startRecording()
    await settle()

    #expect(controller.recorder.state == .idle)
    #expect(controller.recordingSessionState == .idle)
    #expect(toast.errors.count == 1)
    #expect(toast.errors[0].title == "Model Not Ready")
  }

  @Test func stopAndTranscribeShortRecordingCancelsAndResetsState() async {
    let toast = TestToastPresenter()
    let controller = makeController(toast: toast)
    var endedCount = 0
    controller.onRecordingEnded = { endedCount += 1 }
    controller.recorder.state = .recording
    controller.setRecordingSessionStateForTesting(.recording)
    controller.recorder.currentDuration = 0.5
    controller.partialTranscript = "partial text"
    controller.handleCancelRecordingShortcut()

    controller.stopAndTranscribe()
    await settle()

    #expect(controller.recorder.state == .idle)
    #expect(controller.recordingSessionState == .idle)
    #expect(controller.partialTranscript.isEmpty)
    #expect(controller.overlayHint == nil)
    #expect(endedCount == 1)
    #expect(toast.messages.isEmpty)
    #expect(toast.errors.isEmpty)
  }

  @Test func cancelRecordingShowsCancellationStatusAndClearsPartialTranscript() async {
    let toast = TestToastPresenter()
    let controller = makeController(toast: toast)
    var endedCount = 0
    controller.onRecordingEnded = { endedCount += 1 }
    controller.recorder.state = .recording
    controller.setRecordingSessionStateForTesting(.recording)
    controller.partialTranscript = "partial text"
    controller.handleCancelRecordingShortcut()

    controller.cancelRecording()
    await settle()

    #expect(controller.recorder.state == .idle)
    #expect(controller.recordingSessionState == .idle)
    #expect(controller.partialTranscript.isEmpty)
    #expect(controller.overlayHint == nil)
    #expect(controller.overlayStatus?.kind == .warning)
    #expect(controller.overlayStatus?.title == "Recording Canceled")
    #expect(endedCount == 1)
  }

  @Test func recordingInterruptionResetsStateAndShowsErrorToast() async {
    let toast = TestToastPresenter()
    let controller = makeController(toast: toast)
    var endedCount = 0
    controller.onRecordingEnded = { endedCount += 1 }
    controller.recorder.state = .recording
    controller.setRecordingSessionStateForTesting(.recording)
    controller.partialTranscript = "partial text"
    controller.overlayStatus = OverlayStatus(kind: .warning, title: "Existing", message: "status")
    controller.handleCancelRecordingShortcut()

    controller.recorder.onRecordingInterrupted?("Mic disconnected")
    await settle()

    #expect(controller.recorder.state == .idle)
    #expect(controller.recordingSessionState == .idle)
    #expect(controller.partialTranscript.isEmpty)
    #expect(controller.overlayStatus?.kind == .error)
    #expect(controller.overlayStatus?.title == "Recording Failed")
    #expect(controller.overlayStatus?.message == "Mic disconnected")
    #expect(controller.overlayHint == nil)
    #expect(endedCount == 1)
    #expect(toast.errors.isEmpty)
  }

  @Test func cancelRecordingShortcutShowsAttachedOverlayHintInsteadOfToast() {
    let toast = TestToastPresenter()
    let controller = makeController(toast: toast)
    controller.recorder.state = .recording
    controller.setRecordingSessionStateForTesting(.recording)

    controller.handleCancelRecordingShortcut()

    #expect(controller.overlayHint?.message == "Press Esc again to discard")
    #expect(toast.messages.isEmpty)
  }

  @Test func cancelRecordingShortcutUsesSessionStateAsSourceOfTruth() {
    let toast = TestToastPresenter()
    let controller = makeController(toast: toast)
    controller.recorder.state = .idle
    controller.setRecordingSessionStateForTesting(.recording)

    controller.handleCancelRecordingShortcut()

    #expect(controller.overlayHint?.message == "Press Esc again to discard")
    #expect(toast.messages.isEmpty)
  }

  @Test func cancelRecordingShortcutSecondPressCancelsRecording() async {
    let toast = TestToastPresenter()
    let controller = makeController(toast: toast)
    controller.recorder.state = .recording
    controller.setRecordingSessionStateForTesting(.recording)
    controller.partialTranscript = "partial text"

    controller.handleCancelRecordingShortcut()
    controller.handleCancelRecordingShortcut()
    await settle()

    #expect(controller.recorder.state == .idle)
    #expect(controller.recordingSessionState == .idle)
    #expect(controller.overlayHint == nil)
    #expect(controller.overlayStatus?.title == "Recording Canceled")
  }

  @Test func transcribeSuccessfulResultCopiesTextAndSavesRecording() async throws {
    let toast = TestToastPresenter()
    let transcription = TestTranscriptionProvider()
    transcription.result = TranscriptionResult(
      text: "hello world",
      segments: [
        TranscriptionSegment(start: 0, end: 1.2, text: "hello world", words: nil)
      ],
      language: "en",
      duration: 0.4,
      model: "parakeet-test"
    )
    let recordings = TestRecordingPersistence()
    let pasteboard = TestPasteboardWriter()
    let controller = RecordingController(
      toast: toast,
      transcriptionProvider: transcription,
      recordingHistory: recordings,
      pasteboardWriter: pasteboard
    )
    let audioURL = try makeAudioFile(named: "success.wav", size: 8)
    controller.recorder.state = .processing
    controller.setRecordingSessionStateForTesting(.processing, recordingId: "recording-123")
    controller.partialTranscript = "partial text"
    controller.overlayStatus = OverlayStatus(kind: .warning, title: "Existing", message: "status")
    recordings.onCompletedSave = { [weak controller] in
      #expect(controller?.recordingSessionState == .idle)
      #expect(pasteboard.copiedTexts == ["hello world"])
    }

    await controller.transcribe(
      CompletedRecordingCapture(
        audioURL: audioURL,
        recordingId: "recording-123",
        duration: 2.5,
        sampleRate: 16_000,
        inputDeviceName: "Test Mic"
      ))

    #expect(controller.recorder.state == .idle)
    #expect(controller.recordingSessionState == .idle)
    #expect(controller.partialTranscript.isEmpty)
    #expect(controller.overlayStatus?.kind == .success)
    #expect(controller.overlayStatus?.title == "Paste Sent")
    #expect(toast.errors.isEmpty)
    #expect(pasteboard.copiedTexts == ["hello world"])
    #expect(recordings.completedRecordings.count == 1)
    #expect(recordings.failedRecordings.isEmpty)
    #expect(recordings.completedRecordings[0].id == "recording-123")
    #expect(recordings.completedRecordings[0].recording.fileSize == 8)
    #expect(recordings.completedRecordings[0].transcription?.text == "hello world")
  }

  @Test func failedPasteLeavesTranscriptReadyToCopy() async throws {
    let transcription = TestTranscriptionProvider()
    transcription.result = TranscriptionResult(
      text: "Copy this transcript", segments: [], language: nil, duration: 0.1, model: "test")
    let history = TestRecordingPersistence()
    let pasteboard = TestPasteboardWriter()
    pasteboard.delivery = .copyRequired(.clipboardWriteFailed)
    let controller = RecordingController(
      toast: TestToastPresenter(), transcriptionProvider: transcription, recordingHistory: history,
      pasteboardWriter: pasteboard)
    let audioURL = try makeAudioFile(named: "copy-recovery.wav", size: 8)
    controller.recorder.state = .processing
    controller.setRecordingSessionStateForTesting(.processing, recordingId: "copy-recovery")

    await controller.transcribe(
      CompletedRecordingCapture(
        audioURL: audioURL, recordingId: "copy-recovery", duration: 2, sampleRate: 16_000,
        inputDeviceName: "Test Mic"))

    #expect(controller.overlayStatus?.title == "Transcript Ready")
    #expect(controller.lastTranscript == "Copy this transcript")
    #expect(history.completedRecordings.first?.transcription?.text == "Copy this transcript")
    #expect(pasteboard.copiedTexts.isEmpty)
    #expect(controller.copyLastTranscript())
    #expect(pasteboard.copiedTexts == ["Copy this transcript"])
  }

  @Test func transcribeEmptyResultClearsStateAndShowsErrorWithoutPersisting() async throws {
    let toast = TestToastPresenter()
    let transcription = TestTranscriptionProvider()
    transcription.result = TranscriptionResult(
      text: "",
      segments: [],
      language: "en",
      duration: 0.2,
      model: "parakeet-test"
    )
    let recordings = TestRecordingPersistence()
    let pasteboard = TestPasteboardWriter()
    let controller = RecordingController(
      toast: toast,
      transcriptionProvider: transcription,
      recordingHistory: recordings,
      pasteboardWriter: pasteboard
    )
    let audioURL = try makeAudioFile(named: "empty.wav", size: 4)
    controller.recorder.state = .processing
    controller.setRecordingSessionStateForTesting(.processing, recordingId: "recording-empty")
    controller.partialTranscript = "partial text"
    controller.overlayStatus = OverlayStatus(kind: .warning, title: "Existing", message: "status")

    await controller.transcribe(
      CompletedRecordingCapture(
        audioURL: audioURL,
        recordingId: "recording-empty",
        duration: 1.4,
        sampleRate: 44_100,
        inputDeviceName: "Test Mic"
      ))

    #expect(controller.recorder.state == .idle)
    #expect(controller.recordingSessionState == .idle)
    #expect(controller.partialTranscript.isEmpty)
    #expect(controller.overlayStatus?.kind == .error)
    #expect(controller.overlayStatus?.title == "Empty Transcription")
    #expect(controller.overlayStatus?.message == "No speech detected in recording.")
    #expect(toast.errors.isEmpty)
    #expect(pasteboard.copiedTexts.isEmpty)
    #expect(recordings.completedRecordings.isEmpty)
    #expect(recordings.failedRecordings.isEmpty)
  }

  @Test func transcribeFailureShowsErrorAndSavesFailedRecording() async throws {
    let toast = TestToastPresenter()
    let transcription = TestTranscriptionProvider()
    transcription.error = NSError(
      domain: "RecordingControllerTests",
      code: 7,
      userInfo: [NSLocalizedDescriptionKey: "transcriber exploded"]
    )
    let recordings = TestRecordingPersistence()
    let pasteboard = TestPasteboardWriter()
    let controller = RecordingController(
      toast: toast,
      transcriptionProvider: transcription,
      recordingHistory: recordings,
      pasteboardWriter: pasteboard
    )
    let audioURL = try makeAudioFile(named: "failure.wav", size: 6)
    controller.recorder.state = .processing
    controller.setRecordingSessionStateForTesting(.processing, recordingId: "recording-failure")
    controller.partialTranscript = "partial text"
    controller.overlayStatus = OverlayStatus(kind: .warning, title: "Existing", message: "status")

    await controller.transcribe(
      CompletedRecordingCapture(
        audioURL: audioURL,
        recordingId: "recording-failure",
        duration: 3.1,
        sampleRate: 48_000,
        inputDeviceName: "Desk Mic"
      ))

    #expect(controller.recorder.state == .idle)
    #expect(controller.recordingSessionState == .idle)
    #expect(controller.partialTranscript.isEmpty)
    #expect(controller.overlayStatus?.kind == .error)
    #expect(controller.overlayStatus?.title == "Transcription Failed")
    #expect(controller.overlayStatus?.message == "transcriber exploded")
    #expect(toast.errors.isEmpty)
    #expect(pasteboard.copiedTexts.isEmpty)
    #expect(recordings.completedRecordings.isEmpty)
    #expect(recordings.failedRecordings.count == 1)
    #expect(recordings.failedRecordings[0].id == "recording-failure")
    #expect(recordings.failedRecordings[0].status == .failed)
    #expect(recordings.failedRecordings[0].transcription == nil)
  }

  private func settle() async {
    await Task.yield()
    try? await Task.sleep(for: .milliseconds(20))
    await Task.yield()
  }

  private func makeController(
    toast: TestToastPresenter = TestToastPresenter(),
    transcriptionProvider: TestTranscriptionProvider = TestTranscriptionProvider()
  ) -> RecordingController {
    RecordingController(
      toast: toast,
      transcriptionProvider: transcriptionProvider,
      recordingHistory: TestRecordingPersistence(),
      pasteboardWriter: TestPasteboardWriter()
    )
  }

  private func makeAudioFile(named name: String, size: Int) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ParaDictTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try Data(repeating: 0xAB, count: size).write(to: url)
    return url
  }
}
