import AppKit
import Foundation
import Observation

struct MenuBarSnapshot: Sendable {
  let recordingState: RecordingState
  let modelReadiness: ModelReadinessMenuPresentation
  let allPermissionsGranted: Bool
  let accessibilityGranted: Bool
  let microphoneGranted: Bool
  let microphoneNeedsPrompt: Bool
  let inputMode: MicInputMode
  let selectedDeviceUID: String?
  let systemDefaultDeviceName: String
  let effectiveDeviceName: String
  let isSelectedDeviceAvailable: Bool
  let availableDevices: [AudioInputDevice]
  let toggleRecordingShortcut: CustomShortcut?
  let cleanup: CleanupMenuPresentation
}

@Observable
@MainActor
final class MenuBarViewModel: Sendable {
  private let recordingController: RecordingController
  private let recordingHistory: RecordingHistory
  private let permissions: PermissionsManager
  private let pasteboard: PasteboardService
  private let hotkeyRouter: HotkeyRouter
  private let cleanupService: CleanupTaggerService
  private let openRecordingsFolderAction: @MainActor () -> Void
  private let quitApplicationAction: @MainActor () -> Void

  init(
    recordingController: RecordingController,
    recordingHistory: RecordingHistory,
    permissions: PermissionsManager,
    pasteboard: PasteboardService,
    hotkeyRouter: HotkeyRouter,
    cleanupService: CleanupTaggerService = CleanupTaggerService(),
    openRecordingsFolderAction: @escaping @MainActor () -> Void = {
      NSWorkspace.shared.selectFile(
        nil,
        inFileViewerRootedAtPath: Recording.baseDirectory.path
      )
    },
    quitApplicationAction: @escaping @MainActor () -> Void = {
      NSApplication.shared.terminate(nil)
    }
  ) {
    self.recordingController = recordingController
    self.recordingHistory = recordingHistory
    self.permissions = permissions
    self.pasteboard = pasteboard
    self.hotkeyRouter = hotkeyRouter
    self.cleanupService = cleanupService
    self.openRecordingsFolderAction = openRecordingsFolderAction
    self.quitApplicationAction = quitApplicationAction
  }

  var snapshot: MenuBarSnapshot {
    let audioDevice = recordingController.audioDeviceSnapshot
    return MenuBarSnapshot(
      recordingState: recordingController.displayState,
      modelReadiness: recordingController.modelReadinessPresentation,
      allPermissionsGranted: permissions.allGranted,
      accessibilityGranted: permissions.accessibilityGranted,
      microphoneGranted: permissions.microphoneGranted,
      microphoneNeedsPrompt: permissions.microphoneNeedsPrompt,
      inputMode: audioDevice.inputMode,
      selectedDeviceUID: audioDevice.selectedDeviceUID,
      systemDefaultDeviceName: audioDevice.systemDefaultDeviceName,
      effectiveDeviceName: audioDevice.effectiveDeviceName,
      isSelectedDeviceAvailable: audioDevice.isSelectedDeviceAvailable,
      availableDevices: audioDevice.availableDevices,
      toggleRecordingShortcut: CustomShortcutStorage.get(.toggleRecording),
      cleanup: cleanupService.menuPresentation
    )
  }

  var recordingDuration: TimeInterval { recordingController.recorder.currentDuration }
  var historyStatistics: RecordingStatistics { recordingHistory.statistics }
  var historyItems: [Recording] { recordingHistory.recordings }

  var canCopyLastTranscript: Bool {
    recordingController.lastTranscript != nil || recordingHistory.latestTranscript != nil
  }

  func copyLastTranscript() -> Bool {
    if recordingController.lastTranscript != nil { return recordingController.copyLastTranscript() }
    guard let transcript = recordingHistory.latestTranscript else {
      return false
    }
    return pasteboard.copy(transcript.text)
  }

  func selectDevice(_ device: AudioInputDevice) {
    recordingController.selectDevice(device)
  }

  func selectSystemDefaultMicrophone() {
    recordingController.selectSystemDefaultMicrophone()
  }

  func updateToggleRecordingShortcut(_ shortcut: CustomShortcut?) {
    hotkeyRouter.updateShortcut(shortcut, for: .toggleRecording)
  }

  func setCleanupEnabled(_ enabled: Bool) {
    cleanupService.setEnabled(enabled)
  }

  func setCleanupPrefersFastPaste(_ enabled: Bool) {
    cleanupService.setPrefersFastPaste(enabled)
  }

  func retryModelLoading() {
    recordingController.retryModelLoading()
  }

  func requestMicrophone() async {
    await permissions.requestMicrophone()
  }

  func refreshPermissions() { permissions.refresh() }

  func openAccessibilitySettings() {
    permissions.openAccessibilitySettings()
  }

  func copyRecordingText(_ text: String) -> Bool {
    pasteboard.copy(text)
  }

  func deleteRecording(_ recording: Recording) async throws {
    try await recordingHistory.delete(recording)
    recordingController.forgetTranscript(for: recording.id)
  }

  func openRecordingsFolder() {
    openRecordingsFolderAction()
  }

  func quitApplication() {
    quitApplicationAction()
  }
}
