import AppKit
import Testing

@testable import ParaDict

@MainActor
struct PasteboardServiceTests {
  @Test func dispatchesPasteImmediatelyAndRestoresClipboardAfterward() {
    let pasteboard = FakePasteboard()
    pasteboard.seedString("old clipboard")
    let scheduler = TestPasteboardScheduler()
    var pastedText: String?
    let service = PasteboardService(
      pasteboard: pasteboard,
      scheduler: scheduler,
      pasteAction: { pastedText = pasteboard.currentString }
    )

    service.copyAndPaste("dictated text")

    #expect(pastedText == "dictated text")
    #expect(scheduler.delays == [0.3])

    scheduler.runNext()

    #expect(pasteboard.currentString == "old clipboard")
  }

  @Test func skipsRestoreWhenClipboardChangesAfterPaste() {
    let pasteboard = FakePasteboard()
    pasteboard.seedString("old clipboard")
    let scheduler = TestPasteboardScheduler()
    let service = PasteboardService(
      pasteboard: pasteboard,
      scheduler: scheduler,
      pasteAction: {}
    )

    service.copyAndPaste("dictated text")

    pasteboard.simulateExternalCopy("external change")
    scheduler.runNext()

    #expect(pasteboard.currentString == "external change")
  }

  @Test func consecutivePastesPreserveTheOriginalClipboard() {
    let pasteboard = FakePasteboard()
    pasteboard.seedString("old clipboard")
    let scheduler = TestPasteboardScheduler()
    let service = PasteboardService(pasteboard: pasteboard, scheduler: scheduler, pasteAction: {})

    service.copyAndPaste("first dictation")
    service.copyAndPaste("second dictation")
    scheduler.runNext()
    #expect(pasteboard.currentString == "second dictation")
    scheduler.runNext()
    #expect(pasteboard.currentString == "old clipboard")
  }
}

private final class FakePasteboard: PasteboardAccess {
  private(set) var changeCount: Int = 0
  private var snapshot: PasteboardSnapshot?

  var currentString: String? {
    guard
      let rawValue = snapshot?.first?[NSPasteboard.PasteboardType.string.rawValue],
      let string = String(data: rawValue, encoding: .utf8)
    else {
      return nil
    }
    return string
  }

  func seedString(_ string: String) {
    snapshot = Self.snapshot(for: string)
    changeCount += 1
  }

  func simulateExternalCopy(_ string: String) {
    snapshot = Self.snapshot(for: string)
    changeCount += 1
  }

  func snapshotContents() -> PasteboardSnapshot? {
    snapshot
  }

  @discardableResult
  func setString(_ text: String) -> Bool {
    snapshot = Self.snapshot(for: text)
    changeCount += 1
    return true
  }

  func restoreContents(_ snapshot: PasteboardSnapshot) {
    self.snapshot = snapshot
    changeCount += 1
  }

  private static func snapshot(for string: String) -> PasteboardSnapshot {
    [[NSPasteboard.PasteboardType.string.rawValue: Data(string.utf8)]]
  }
}

private final class TestPasteboardScheduler: PasteboardScheduler {
  private var operations: [@MainActor () -> Void] = []
  private(set) var delays: [TimeInterval] = []

  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void) {
    delays.append(delay)
    operations.append(operation)
  }

  func runNext() {
    let operation = operations.removeFirst()
    operation()
  }
}
