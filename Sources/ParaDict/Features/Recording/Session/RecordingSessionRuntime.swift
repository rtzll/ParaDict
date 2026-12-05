import Foundation

private struct ActiveCaptureContext {
  let recordingId: String
  var warningShown = false
  var streamingSession: LivePreviewSession?
  var previewStartupTask: Task<Void, Never>?
}

private struct CancelShortcutConfirmationContext {
  let hint: OverlayHint
  let task: Task<Void, Never>
}

@MainActor
private final class CaptureTransitionGate {
  private var owner: UUID?

  func perform(_ operation: () async -> Void) async {
    guard owner == nil else { return }
    let token = UUID()
    owner = token
    defer { if owner == token { owner = nil } }
    await operation()
  }

  func reset() {
    owner = nil
  }
}

@MainActor
final class RecordingSessionRuntime: Sendable {
  private var activeCaptureContext: ActiveCaptureContext?
  private var sessionStateMachine = RecordingSessionStateMachine()
  private let captureTransitionGate = CaptureTransitionGate()
  private var cancelShortcutConfirmationContext: CancelShortcutConfirmationContext?
  private let cancelShortcutConfirmationWindow: TimeInterval
  private let onOverlayHintChange: @MainActor (OverlayHint?) -> Void

  init(
    cancelShortcutConfirmationWindow: TimeInterval = 1.5,
    onOverlayHintChange: @escaping @MainActor (OverlayHint?) -> Void = { _ in }
  ) {
    self.cancelShortcutConfirmationWindow = cancelShortcutConfirmationWindow
    self.onOverlayHintChange = onOverlayHintChange
  }

  var recordingState: RecordingSessionState { sessionStateMachine.state }
  var overlayHint: OverlayHint? { cancelShortcutConfirmationContext?.hint }
  var currentRecordingId: String? { activeCaptureContext?.recordingId }
  var isCancelShortcutArmed: Bool { cancelShortcutConfirmationContext != nil }
  var hasShownDurationWarning: Bool { activeCaptureContext?.warningShown == true }

  func markDurationWarningShown() {
    guard var context = activeCaptureContext else { return }
    context.warningShown = true
    activeCaptureContext = context
  }

  func beginActiveCapture(recordingId: String) {
    activeCaptureContext = ActiveCaptureContext(recordingId: recordingId)
  }

  func clearActiveCapture() {
    activeCaptureContext?.previewStartupTask?.cancel()
    activeCaptureContext = nil
  }

  func ownsCapture(_ recordingId: String, in state: RecordingSessionState) -> Bool {
    currentRecordingId == recordingId && recordingState == state
  }

  func setPreviewStartupTask(_ task: Task<Void, Never>?) {
    activeCaptureContext?.previewStartupTask = task
  }

  func setActiveStreamingSession(_ session: LivePreviewSession?) {
    guard var context = activeCaptureContext else { return }
    context.streamingSession = session
    activeCaptureContext = context
  }

  func takeActiveStreamingSession() -> LivePreviewSession? {
    guard var context = activeCaptureContext else { return nil }
    let session = context.streamingSession
    context.streamingSession = nil
    context.previewStartupTask?.cancel()
    context.previewStartupTask = nil
    activeCaptureContext = context
    return session
  }

  func performTransition(_ operation: () async -> Void) async {
    await captureTransitionGate.perform(operation)
  }

  func resetTransitionGate() {
    captureTransitionGate.reset()
  }

  @discardableResult
  func beginStarting() -> Bool {
    sessionStateMachine.beginStarting()
  }

  @discardableResult
  func markRecordingStarted() -> Bool {
    sessionStateMachine.markRecordingStarted()
  }

  @discardableResult
  func markStartFailed() -> Bool {
    sessionStateMachine.markStartFailed()
  }

  @discardableResult
  func beginProcessing() -> Bool {
    sessionStateMachine.beginProcessing()
  }

  @discardableResult
  func finishRecordingCancellation() -> Bool {
    sessionStateMachine.finishRecordingCancellation()
  }

  @discardableResult
  func finishProcessing() -> Bool {
    guard sessionStateMachine.finishProcessing() else { return false }
    clearActiveCapture()
    return true
  }

  @discardableResult
  func resetAfterInterruption() -> Bool {
    sessionStateMachine.resetAfterInterruption()
  }

  func forceStateForTesting(_ state: RecordingSessionState) {
    sessionStateMachine = RecordingSessionStateMachine(state: state)
  }

  func armCancelShortcut() {
    cancelShortcutConfirmationContext?.task.cancel()
    let hint = OverlayHint(message: "Press Esc again to discard")
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      try? await Task.sleep(for: .seconds(self.cancelShortcutConfirmationWindow))
      guard !Task.isCancelled else { return }
      self.clearPendingCancelShortcut()
    }
    cancelShortcutConfirmationContext = CancelShortcutConfirmationContext(hint: hint, task: task)
    onOverlayHintChange(hint)
  }

  func clearPendingCancelShortcut() {
    guard cancelShortcutConfirmationContext != nil else { return }
    cancelShortcutConfirmationContext?.task.cancel()
    cancelShortcutConfirmationContext = nil
    onOverlayHintChange(nil)
  }

  #if DEBUG
    func awaitPreviewStartupForTesting() async {
      await activeCaptureContext?.previewStartupTask?.value
    }

    /// Awaits the scheduled auto-expiry of the cancel-shortcut hint. Lets tests
    /// assert post-expiry state without relying on wall-clock sleeps.
    func awaitCancelShortcutExpiryForTesting() async {
      await cancelShortcutConfirmationContext?.task.value
    }
  #endif
}
