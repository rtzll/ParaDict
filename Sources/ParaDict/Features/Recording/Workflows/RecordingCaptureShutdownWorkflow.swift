import Foundation

@MainActor
protocol RecordingCaptureStopping: AnyObject {
  var currentDuration: TimeInterval { get }
  var actualSampleRate: Double { get }
  var actualInputDeviceName: String { get }
  func stopRecording() async -> URL?
  func cancelRecording() async
  func reset()
}

@MainActor
final class RecordingCaptureShutdownWorkflow: Sendable {
  private let recorder: RecordingCaptureStopping
  private let mediaPlayback: MediaPlaybackController
  private let sessionRuntime: RecordingSessionRuntime
  private let clearRecordingPresentation: @MainActor () -> Void
  private let clearOverlayStatus: @MainActor () -> Void

  init(
    recorder: RecordingCaptureStopping,
    mediaPlayback: MediaPlaybackController = MediaPlaybackController(),
    sessionRuntime: RecordingSessionRuntime,
    clearRecordingPresentation: @escaping @MainActor () -> Void,
    clearOverlayStatus: @escaping @MainActor () -> Void
  ) {
    self.recorder = recorder
    self.mediaPlayback = mediaPlayback
    self.sessionRuntime = sessionRuntime
    self.clearRecordingPresentation = clearRecordingPresentation
    self.clearOverlayStatus = clearOverlayStatus
  }

  func discardActiveCapture() async {
    await cancelStreamingSession()
    clearRecordingPresentation()
    await recorder.cancelRecording()
    await mediaPlayback.restoreAfterRecording()
    recorder.reset()
    sessionRuntime.clearActiveCapture()
    sessionRuntime.finishRecordingCancellation()
  }

  func stopCaptureForTranscription() async -> CompletedRecordingCapture? {
    let latency = DictationLatency()
    latency.mark(.stopAccepted)
    let duration = recorder.currentDuration
    let sampleRate = recorder.actualSampleRate
    let inputDeviceName = recorder.actualInputDeviceName

    guard duration >= 1.0 else {
      await discardActiveCapture()
      return nil
    }

    let audioURL = await recorder.stopRecording()
    latency.mark(.captureStopped)
    await mediaPlayback.restoreAfterRecording()
    latency.mark(.mediaRestored)

    guard let audioURL else {
      await cancelStreamingSession()
      clearRecordingPresentation()
      recorder.reset()
      sessionRuntime.clearActiveCapture()
      sessionRuntime.finishRecordingCancellation()
      return nil
    }

    await cancelStreamingSession()
    clearOverlayStatus()
    sessionRuntime.beginProcessing()

    let recordingId = sessionRuntime.currentRecordingId ?? Recording.generateId()
    sessionRuntime.clearActiveCapture()

    return CompletedRecordingCapture(
      audioURL: audioURL,
      recordingId: recordingId,
      duration: duration,
      sampleRate: sampleRate,
      inputDeviceName: inputDeviceName,
      latency: latency
    )
  }

  func stopCaptureForCancellation() async -> URL? {
    let audioURL = await recorder.stopRecording()
    await mediaPlayback.restoreAfterRecording()
    await cancelStreamingSession()
    clearRecordingPresentation()
    recorder.reset()
    sessionRuntime.clearActiveCapture()
    sessionRuntime.finishRecordingCancellation()
    return audioURL
  }

  private func cancelStreamingSession() async {
    let session = sessionRuntime.takeActiveStreamingSession()
    await session?.cancel()
  }
}

extension AudioRecorder: RecordingCaptureStopping {}
