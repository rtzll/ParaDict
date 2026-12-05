import AppKit
import Carbon.HIToolbox
import Foundation
import os.log

typealias PasteboardSnapshot = [[String: Data]]

@MainActor
protocol PasteboardAccess: AnyObject {
  var changeCount: Int { get }
  func snapshotContents() -> PasteboardSnapshot?
  @discardableResult func setString(_ text: String) -> Bool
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

  @discardableResult
  func setString(_ text: String) -> Bool {
    pasteboard.clearContents()
    return pasteboard.setString(text, forType: .string)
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

    pasteboard.writeObjects(items)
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
  private let pasteAction: (@MainActor () -> Void)?
  private var pendingRestore: (contents: PasteboardSnapshot?, changeCount: Int)?

  init(
    pasteboard: PasteboardAccess = SystemPasteboardAccess(),
    scheduler: PasteboardScheduler = DispatchPasteboardScheduler(),
    pasteAction: (@MainActor () -> Void)? = nil
  ) {
    self.pasteboard = pasteboard
    self.scheduler = scheduler
    self.pasteAction = pasteAction
  }

  @discardableResult
  func copy(_ text: String) -> Bool {
    pasteboard.setString(text)
  }

  @discardableResult
  func copyAndPaste(_ text: String, latency: DictationLatency? = nil) -> Bool {
    let changeCountBefore = pasteboard.changeCount
    let savedContents = clipboardBeforePaste()
    latency?.mark(.clipboardSnapshotted)

    guard pasteboard.changeCount == changeCountBefore else {
      logger.error("Clipboard changed while preparing to paste")
      return false
    }

    guard copy(text) else {
      logger.error("Failed to copy text to clipboard")
      if let savedContents, pasteboard.changeCount != changeCountBefore {
        pasteboard.restoreContents(savedContents)
      }
      return false
    }

    let changeCountAfter = pasteboard.changeCount
    guard changeCountAfter != changeCountBefore else {
      logger.error("Copy did not change clipboard")
      return false
    }

    pendingRestore = (savedContents, changeCountAfter)
    let didDispatch = performPaste()
    if didDispatch {
      latency?.mark(.pasteDispatched)
    }

    // The target app reads the clipboard asynchronously after receiving ⌘V.
    scheduler.schedule(after: 0.3) { [weak self] in
      self?.restorePasteboardContents(expectedChangeCount: changeCountAfter)
    }
    return didDispatch
  }

  private func clipboardBeforePaste() -> PasteboardSnapshot? {
    if let pendingRestore, pendingRestore.changeCount == pasteboard.changeCount {
      return pendingRestore.contents
    }
    return pasteboard.snapshotContents()
  }

  private func restorePasteboardContents(expectedChangeCount: Int) {
    guard let pendingRestore, pendingRestore.changeCount == expectedChangeCount else { return }
    self.pendingRestore = nil

    guard pasteboard.changeCount == expectedChangeCount else {
      logger.info("Clipboard changed after paste, skipping restore")
      return
    }

    guard let contents = pendingRestore.contents else { return }
    pasteboard.restoreContents(contents)
    logger.info("Clipboard restored")
  }

  private func performPaste() -> Bool {
    if let pasteAction {
      pasteAction()
      return true
    }
    return simulatePaste()
  }

  // MARK: - Keystroke Simulation

  private func simulatePaste() -> Bool {
    let source = CGEventSource(stateID: .hidSystemState)

    guard
      let keyDown = CGEvent(
        keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
      let keyUp = CGEvent(
        keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
    else {
      logger.error("Failed to create paste keystroke")
      return false
    }
    keyDown.flags = .maskCommand
    keyUp.flags = .maskCommand
    keyDown.post(tap: .cghidEventTap)
    keyUp.post(tap: .cghidEventTap)

    return true
  }
}
