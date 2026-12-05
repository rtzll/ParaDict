import Foundation

@MainActor
protocol RecordingCaptureStopping: AnyObject {
  var currentDuration: TimeInterval { get }
  var actualSampleRate: Double { get }
  var actualInputDeviceName: String { get }
  func stopRecording() async -> StoppedAudioCapture?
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
    let recordingId = sessionRuntime.currentRecordingId
    await cancelStreamingSession()
    guard stillOwns(recordingId, state: .recording) else { return }
    clearRecordingPresentation()
    await recorder.cancelRecording()
    guard stillOwns(recordingId, state: .recording) else { return }
    await mediaPlayback.restoreAfterRecording()
    guard stillOwns(recordingId, state: .recording) else { return }
    recorder.reset()
    sessionRuntime.clearActiveCapture()
    sessionRuntime.finishRecordingCancellation()
  }

  func stopCaptureForTranscription(
    latency: DictationLatency = DictationLatency(), pasteDestination: PasteDestination? = nil
  ) async -> CompletedRecordingCapture? {
    latency.mark(.stopAccepted)
    let duration = recorder.currentDuration
    let sampleRate = recorder.actualSampleRate
    let inputDeviceName = recorder.actualInputDeviceName

    guard duration >= 1.0 else {
      await discardActiveCapture()
      return nil
    }

    let activeRecordingId = sessionRuntime.currentRecordingId
    guard sessionRuntime.beginProcessing() else { return nil }
    clearOverlayStatus()

    let streamingSession = sessionRuntime.takeActiveStreamingSession()
    async let stopPreview: Void? = streamingSession?.stopPreview()
    let stoppedCapture = await recorder.stopRecording()
    latency.mark(.captureStopped)
    _ = await stopPreview

    guard sessionRuntime.recordingState == .processing,
      sessionRuntime.currentRecordingId == activeRecordingId
    else {
      await streamingSession?.cancel()
      return nil
    }

    mediaPlayback.beginRestoration(latency: latency)
    guard let stoppedCapture else {
      await streamingSession?.cancel()
      guard stillOwns(activeRecordingId, state: .processing) else { return nil }
      clearRecordingPresentation()
      recorder.reset()
      sessionRuntime.finishProcessing()
      return nil
    }

    let streamedAudio = await streamingSession?.finishInput(
      expectedFrameCount: stoppedCapture.frameCount)
    guard sessionRuntime.recordingState == .processing,
      sessionRuntime.currentRecordingId == activeRecordingId
    else { return nil }
    latency.mark(.audioPrepared)
    let recordingId = activeRecordingId ?? Recording.generateId()

    return CompletedRecordingCapture(
      audioURL: stoppedCapture.url,
      recordingId: recordingId,
      duration: stoppedCapture.frameCount.map { Double($0) / sampleRate } ?? duration,
      sampleRate: sampleRate,
      inputDeviceName: inputDeviceName,
      latency: latency,
      streamedAudio: streamedAudio,
      pasteDestination: pasteDestination
    )
  }

  func stopCaptureForCancellation() async -> (audioURL: URL?, finished: Bool) {
    let recordingId = sessionRuntime.currentRecordingId
    let streamingSession = sessionRuntime.takeActiveStreamingSession()
    async let cancelPreview: Void? = streamingSession?.cancel()
    let audioURL = await recorder.stopRecording()?.url
    _ = await cancelPreview
    guard stillOwns(recordingId, state: .recording) else { return (audioURL, false) }
    await mediaPlayback.restoreAfterRecording()
    guard stillOwns(recordingId, state: .recording) else { return (audioURL, false) }
    clearRecordingPresentation()
    recorder.reset()
    sessionRuntime.clearActiveCapture()
    sessionRuntime.finishRecordingCancellation()
    return (audioURL, true)
  }

  private func stillOwns(_ recordingId: String?, state: RecordingSessionState) -> Bool {
    sessionRuntime.currentRecordingId == recordingId && sessionRuntime.recordingState == state
  }

  private func cancelStreamingSession() async {
    let session = sessionRuntime.takeActiveStreamingSession()
    await session?.cancel()
  }
}

extension AudioRecorder: RecordingCaptureStopping {}
