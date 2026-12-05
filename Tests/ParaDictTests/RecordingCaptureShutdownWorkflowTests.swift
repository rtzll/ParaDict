import Foundation
import Testing

@testable import ParaDict

@MainActor
struct RecordingCaptureShutdownWorkflowTests {
  @Test func shortRecordingIsDiscardedInsteadOfReturningCapture() async {
    let recorder = WorkflowStoppingRecorder()
    recorder.currentDuration = 0.5
    let sessionRuntime = RecordingSessionRuntime()
    sessionRuntime.beginActiveCapture(recordingId: "recording-short")
    sessionRuntime.forceStateForTesting(.recording)
    var clearedPresentationCount = 0
    var clearedOverlayCount = 0
    let workflow = RecordingCaptureShutdownWorkflow(
      recorder: recorder,
      sessionRuntime: sessionRuntime,
      clearRecordingPresentation: { clearedPresentationCount += 1 },
      clearOverlayStatus: { clearedOverlayCount += 1 }
    )

    let capture = await workflow.stopCaptureForTranscription()

    #expect(capture == nil)
    #expect(recorder.cancelRecordingCalls == 1)
    #expect(recorder.resetCalls == 1)
    #expect(clearedPresentationCount == 1)
    #expect(clearedOverlayCount == 0)
    #expect(sessionRuntime.recordingState == .idle)
    #expect(sessionRuntime.currentRecordingId == nil)
  }

  @Test func successfulStopReturnsCompletedCaptureAndEntersProcessing() async throws {
    let recorder = WorkflowStoppingRecorder()
    recorder.currentDuration = 2.5
    recorder.actualSampleRate = 16_000
    recorder.actualInputDeviceName = "Desk Mic"
    recorder.stopRecordingResult = try makeAudioFile(named: "capture.wav", size: 8)
    let sessionRuntime = RecordingSessionRuntime()
    sessionRuntime.beginActiveCapture(recordingId: "recording-success")
    sessionRuntime.forceStateForTesting(.recording)
    recorder.onStop = { #expect(sessionRuntime.recordingState == .processing) }
    var clearedPresentationCount = 0
    var clearedOverlayCount = 0
    let workflow = RecordingCaptureShutdownWorkflow(
      recorder: recorder,
      sessionRuntime: sessionRuntime,
      clearRecordingPresentation: { clearedPresentationCount += 1 },
      clearOverlayStatus: { clearedOverlayCount += 1 }
    )

    let capture = await workflow.stopCaptureForTranscription()

    #expect(capture?.recordingId == "recording-success")
    #expect(capture?.duration == 2.5)
    #expect(capture?.sampleRate == 16_000)
    #expect(capture?.inputDeviceName == "Desk Mic")
    #expect(capture?.audioURL == recorder.stopRecordingResult)
    #expect(recorder.stopRecordingCalls == 1)
    #expect(recorder.resetCalls == 0)
    #expect(clearedPresentationCount == 0)
    #expect(clearedOverlayCount == 1)
    #expect(sessionRuntime.recordingState == .processing)
    #expect(sessionRuntime.currentRecordingId == "recording-success")
  }

  @Test func failedStopClearsSessionAndReturnsNil() async {
    let recorder = WorkflowStoppingRecorder()
    recorder.currentDuration = 2.5
    recorder.stopRecordingResult = nil
    let sessionRuntime = RecordingSessionRuntime()
    sessionRuntime.beginActiveCapture(recordingId: "recording-failure")
    sessionRuntime.forceStateForTesting(.recording)
    var clearedPresentationCount = 0
    var clearedOverlayCount = 0
    let workflow = RecordingCaptureShutdownWorkflow(
      recorder: recorder,
      sessionRuntime: sessionRuntime,
      clearRecordingPresentation: { clearedPresentationCount += 1 },
      clearOverlayStatus: { clearedOverlayCount += 1 }
    )

    let capture = await workflow.stopCaptureForTranscription()

    #expect(capture == nil)
    #expect(recorder.stopRecordingCalls == 1)
    #expect(recorder.resetCalls == 1)
    #expect(clearedPresentationCount == 1)
    #expect(clearedOverlayCount == 1)
    #expect(sessionRuntime.recordingState == .idle)
    #expect(sessionRuntime.currentRecordingId == nil)
  }

  @Test func cancellationStopReturnsAudioURLAndClearsSession() async throws {
    let events = TestEventLog()
    let recorder = WorkflowStoppingRecorder()
    recorder.eventLog = events
    recorder.stopRecordingResult = try makeAudioFile(named: "cancel.wav", size: 4)
    let mediaClient = FakeMediaRemote()
    mediaClient.audioActive = true
    let mediaPlayback = MediaPlaybackController(client: mediaClient)
    await mediaPlayback.prepareForRecording()
    mediaClient.audioActive = false
    mediaClient.eventLog = events
    let sessionRuntime = RecordingSessionRuntime()
    sessionRuntime.beginActiveCapture(recordingId: "recording-cancel")
    sessionRuntime.forceStateForTesting(.recording)
    var clearedPresentationCount = 0
    let workflow = RecordingCaptureShutdownWorkflow(
      recorder: recorder,
      mediaPlayback: mediaPlayback,
      sessionRuntime: sessionRuntime,
      clearRecordingPresentation: { clearedPresentationCount += 1 },
      clearOverlayStatus: {}
    )

    let (audioURL, finished) = await workflow.stopCaptureForCancellation()
    #expect(finished)

    #expect(audioURL == recorder.stopRecordingResult)
    #expect(recorder.stopRecordingCalls == 1)
    #expect(recorder.resetCalls == 1)
    #expect(clearedPresentationCount == 1)
    #expect(sessionRuntime.recordingState == .idle)
    #expect(sessionRuntime.currentRecordingId == nil)
    #expect(events.events == ["capture-stop", "play-media"])
  }

  private func makeAudioFile(named name: String, size: Int) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ParaDictShutdownTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try Data(repeating: 0xAB, count: size).write(to: url)
    return url
  }
}

@MainActor
private final class WorkflowStoppingRecorder: RecordingCaptureStopping, @unchecked Sendable {
  var currentDuration: TimeInterval = 0
  var actualSampleRate: Double = 44_100
  var actualInputDeviceName: String = "Test Mic"
  var stopRecordingResult: URL?
  var eventLog: TestEventLog?
  var onStop: (() -> Void)?
  private(set) var stopRecordingCalls = 0
  private(set) var cancelRecordingCalls = 0
  private(set) var resetCalls = 0

  func stopRecording() async -> StoppedAudioCapture? {
    onStop?()
    eventLog?.append("capture-stop")
    stopRecordingCalls += 1
    return stopRecordingResult.map { StoppedAudioCapture(url: $0, frameCount: nil) }
  }

  func cancelRecording() async {
    cancelRecordingCalls += 1
  }

  func reset() {
    resetCalls += 1
  }
}
