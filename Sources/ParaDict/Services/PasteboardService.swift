import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import os.log

typealias PasteboardSnapshot = [[String: Data]]

struct PasteboardWrite {
  let changeCount: Int
  let succeeded: Bool
}

struct PasteDestination: Sendable {
  let processID: pid_t
  let clipboardChangeCount: Int
  let matchesFocus: @MainActor () -> Bool
}

enum TranscriptDelivery: Equatable, Sendable {
  case dispatched
  case copyRequired(PasteFailure)
}

enum PasteFailure: Equatable, Sendable {
  case destinationChanged
  case clipboardChanged
  case clipboardWriteFailed
  case eventUnavailable

  var message: String {
    switch self {
    case .destinationChanged: "The original field is unavailable."
    case .clipboardChanged: "The clipboard changed."
    case .clipboardWriteFailed: "The clipboard could not be written."
    case .eventUnavailable: "The paste shortcut could not be sent."
    }
  }
}

@MainActor
protocol PasteboardAccess: AnyObject {
  var changeCount: Int { get }
  func snapshotContents() -> PasteboardSnapshot?
  func setString(_ text: String) -> PasteboardWrite
  func restoreContents(_ snapshot: PasteboardSnapshot)
}

@MainActor
protocol PasteboardScheduler {
  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void)
}

private final class SystemPasteboardAccess: PasteboardAccess {
  private let pasteboard = NSPasteboard.general

  var changeCount: Int { pasteboard.changeCount }

  func snapshotContents() -> PasteboardSnapshot? {
    guard let items = pasteboard.pasteboardItems else {
      return nil
    }

    var savedItems: PasteboardSnapshot = []
    for item in items {
      var itemData: [String: Data] = [:]
      for type in item.types {
        if let data = item.data(forType: type) {
          itemData[type.rawValue] = data
        }
      }
      if !itemData.isEmpty {
        savedItems.append(itemData)
      }
    }

    return savedItems.isEmpty ? nil : savedItems
  }

  func setString(_ text: String) -> PasteboardWrite {
    let ownership = pasteboard.clearContents()
    let succeeded = pasteboard.setString(text, forType: .string)
    return PasteboardWrite(changeCount: ownership, succeeded: succeeded)
  }

  func restoreContents(_ snapshot: PasteboardSnapshot) {
    pasteboard.clearContents()

    let items = snapshot.map { itemData in
      let item = NSPasteboardItem()
      for (rawType, data) in itemData {
        item.setData(data, forType: NSPasteboard.PasteboardType(rawValue: rawType))
      }
      return item
    }

    if !items.isEmpty { pasteboard.writeObjects(items) }
  }
}

private struct DispatchPasteboardScheduler: PasteboardScheduler {
  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: operation)
  }
}

@MainActor
final class PasteboardService {
  private let logger = Logger(subsystem: Logger.subsystem, category: "PasteboardService")
  private let pasteboard: PasteboardAccess
  private let scheduler: PasteboardScheduler
  private let destinationProvider: @MainActor (Int) -> PasteDestination?
  private let pasteAction: @MainActor (pid_t) -> Bool
  private var pendingRestore: (contents: PasteboardSnapshot?, changeCount: Int)?

  init(
    pasteboard: PasteboardAccess = SystemPasteboardAccess(),
    scheduler: PasteboardScheduler = DispatchPasteboardScheduler(),
    destinationProvider: @escaping @MainActor (Int) -> PasteDestination? = PasteboardService
      .systemDestination,
    pasteAction: @escaping @MainActor (pid_t) -> Bool = PasteboardService.simulatePaste
  ) {
    self.pasteboard = pasteboard
    self.scheduler = scheduler
    self.destinationProvider = destinationProvider
    self.pasteAction = pasteAction
  }

  func captureDestination() -> PasteDestination? {
    destinationProvider(pasteboard.changeCount)
  }

  @discardableResult
  func copy(_ text: String) -> Bool {
    let write = pasteboard.setString(text)
    return write.succeeded && pasteboard.changeCount == write.changeCount
  }

  @discardableResult
  func copyAndPaste(
    _ text: String, to destination: PasteDestination?, latency: DictationLatency? = nil
  ) -> TranscriptDelivery {
    guard let destination, destination.matchesFocus() else {
      return .copyRequired(.destinationChanged)
    }
    let changeCountBefore = destination.clipboardChangeCount
    guard pasteboard.changeCount == changeCountBefore else {
      return .copyRequired(.clipboardChanged)
    }
    let savedContents = clipboardBeforePaste()
    latency?.mark(.clipboardSnapshotted)
    guard pasteboard.changeCount == changeCountBefore else {
      return .copyRequired(.clipboardChanged)
    }

    let write = pasteboard.setString(text)
    let ownership = write.changeCount
    pendingRestore = (savedContents, ownership)
    guard write.succeeded else {
      restorePasteboardContents(expectedChangeCount: ownership, clearIfEmpty: true)
      return .copyRequired(.clipboardWriteFailed)
    }
    guard destination.matchesFocus() else {
      restorePasteboardContents(expectedChangeCount: ownership, clearIfEmpty: true)
      return .copyRequired(.destinationChanged)
    }
    guard pasteboard.changeCount == ownership else {
      pendingRestore = nil
      return .copyRequired(.clipboardChanged)
    }
    guard pasteAction(destination.processID) else {
      restorePasteboardContents(expectedChangeCount: ownership, clearIfEmpty: true)
      return .copyRequired(.eventUnavailable)
    }
    latency?.mark(.pasteDispatched)

    // The target app reads the clipboard asynchronously after receiving ⌘V.
    scheduler.schedule(after: 0.3) { [weak self] in
      self?.restorePasteboardContents(expectedChangeCount: ownership)
    }
    return .dispatched
  }

  private func clipboardBeforePaste() -> PasteboardSnapshot? {
    if let pendingRestore, pendingRestore.changeCount == pasteboard.changeCount {
      return pendingRestore.contents
    }
    return pasteboard.snapshotContents()
  }

  private func restorePasteboardContents(expectedChangeCount: Int, clearIfEmpty: Bool = false) {
    guard let pendingRestore, pendingRestore.changeCount == expectedChangeCount else { return }
    self.pendingRestore = nil

    guard pasteboard.changeCount == expectedChangeCount else {
      logger.info("Clipboard changed after paste, skipping restore")
      return
    }

    if let contents = pendingRestore.contents {
      pasteboard.restoreContents(contents)
    } else if clearIfEmpty {
      pasteboard.restoreContents([])
    }
    logger.info("Clipboard restored")
  }

  private static func systemDestination(clipboardChangeCount: Int) -> PasteDestination? {
    guard let app = NSWorkspace.shared.frontmostApplication, app.isActive,
      app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else { return nil }
    let pid = app.processIdentifier
    let accessibilityApp = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(accessibilityApp, 0.15)
    guard let field = element(kAXFocusedUIElementAttribute, of: accessibilityApp) else {
      return nil
    }
    let window = element(kAXFocusedWindowAttribute, of: accessibilityApp)

    return PasteDestination(processID: pid, clipboardChangeCount: clipboardChangeCount) {
      guard !app.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
        let currentField = element(kAXFocusedUIElementAttribute, of: accessibilityApp),
        CFEqual(field, currentField)
      else { return false }
      let currentWindow = element(kAXFocusedWindowAttribute, of: accessibilityApp)
      if let window {
        guard let currentWindow, CFEqual(window, currentWindow) else { return false }
      } else if currentWindow != nil {
        return false
      }
      return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
  }

  private static func element(_ attribute: String, of app: AXUIElement) -> AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success,
      let value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return (value as! AXUIElement)
  }

  private static func simulatePaste(processID: pid_t) -> Bool {
    guard CGPreflightPostEventAccess() else { return false }
    let source = CGEventSource(stateID: .hidSystemState)

    guard
      let keyDown = CGEvent(
        keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
      let keyUp = CGEvent(
        keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
    else {
      return false
    }
    keyDown.flags = .maskCommand
    keyUp.flags = .maskCommand
    keyDown.postToPid(processID)
    keyUp.postToPid(processID)

    return true
  }
}
