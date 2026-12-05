import AVFoundation
import AppKit
import Foundation
import Observation

@Observable
@MainActor
final class PermissionsManager: Sendable {
  private var microphoneAuthorization: AVAuthorizationStatus = .notDetermined
  private(set) var accessibilityGranted = false
  var microphoneGranted: Bool { microphoneAuthorization == .authorized }
  var microphoneNeedsPrompt: Bool { microphoneAuthorization == .notDetermined }

  var onAllGranted: (() -> Void)?

  private var pollTimer: Timer?
  private var wasAllGranted = false

  init() {
    refresh()
    wasAllGranted = allGranted
  }

  func refresh() {
    microphoneAuthorization = AVCaptureDevice.authorizationStatus(for: .audio)
    // CGEventTap with .defaultTap (active tap) needs Accessibility. Input
    // Monitoring only lists apps that request passive listen-event access.
    accessibilityGranted = AXIsProcessTrusted()

    let newlyGranted = allGranted && !wasAllGranted
    wasAllGranted = allGranted
    if newlyGranted { onAllGranted?() }
  }

  var allGranted: Bool {
    microphoneGranted && accessibilityGranted
  }

  // MARK: - Requests

  func requestMicrophone() async {
    refresh()
    if microphoneNeedsPrompt {
      _ = await AVCaptureDevice.requestAccess(for: .audio)
      refresh()
    } else if !microphoneGranted {
      openMicrophoneSettings()
      startPolling()
    }
  }

  func requestAccessibility() {
    let options: NSDictionary = ["AXTrustedCheckOptionPrompt": false]
    AXIsProcessTrustedWithOptions(options)
  }

  // MARK: - System Settings

  static var accessibilitySettingsTitle: String {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    if version.majorVersion == 27 && version.minorVersion < 3 {
      return "Device Control and Data Access"
    }
    return "Accessibility"
  }

  func openMicrophoneSettings() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    {
      NSWorkspace.shared.open(url)
    }
  }

  func openAccessibilitySettings() {
    // macOS also uses this link for Device Control and Data Access.
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    {
      NSWorkspace.shared.open(url)
    }
  }

  // MARK: - Polling

  func startPolling() {
    guard pollTimer == nil else { return }
    pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.refresh()
        if self.allGranted {
          self.stopPolling()
        }
      }
    }
  }

  func stopPolling() {
    pollTimer?.invalidate()
    pollTimer = nil
  }
}
