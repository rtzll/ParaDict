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
      destinationProvider: destination,
      pasteAction: { _ in
        pastedText = pasteboard.currentString
        return true
      }
    )

    service.copyAndPaste("dictated text", to: service.captureDestination())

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
      destinationProvider: destination,
      pasteAction: { _ in true }
    )

    service.copyAndPaste("dictated text", to: service.captureDestination())

    pasteboard.simulateExternalCopy("external change")
    scheduler.runNext()

    #expect(pasteboard.currentString == "external change")
  }

  @Test func consecutivePastesPreserveTheOriginalClipboard() {
    let pasteboard = FakePasteboard()
    pasteboard.seedString("old clipboard")
    let scheduler = TestPasteboardScheduler()
    let service = PasteboardService(
      pasteboard: pasteboard, scheduler: scheduler, destinationProvider: destination,
      pasteAction: { _ in true })

    service.copyAndPaste("first dictation", to: service.captureDestination())
    service.copyAndPaste("second dictation", to: service.captureDestination())
    scheduler.runNext()
    #expect(pasteboard.currentString == "second dictation")
    scheduler.runNext()
    #expect(pasteboard.currentString == "old clipboard")
  }

  @Test func changedFocusSkipsThePasteAndLeavesTheClipboardAlone() {
    let pasteboard = FakePasteboard()
    pasteboard.seedString("old clipboard")
    let service = PasteboardService(
      pasteboard: pasteboard,
      pasteAction: { _ in
        Issue.record("Paste must stay in the original field")
        return true
      })
    let target = PasteDestination(processID: 42, clipboardChangeCount: pasteboard.changeCount) {
      false
    }
    #expect(service.copyAndPaste("dictated text", to: target) == .copyRequired(.destinationChanged))
    #expect(pasteboard.currentString == "old clipboard")
  }

  @Test func focusChangeDuringClipboardWriteRestoresOriginalContents() {
    let pasteboard = FakePasteboard()
    pasteboard.seedString("old clipboard")
    var focused = true
    pasteboard.onWrite = { focused = false }
    let service = PasteboardService(
      pasteboard: pasteboard,
      pasteAction: { _ in
        Issue.record("Paste must recheck focus after the clipboard write")
        return true
      })
    let target = PasteDestination(processID: 42, clipboardChangeCount: pasteboard.changeCount) {
      focused
    }

    #expect(service.copyAndPaste("dictation", to: target) == .copyRequired(.destinationChanged))
    #expect(pasteboard.currentString == "old clipboard")
  }

  @Test func replacesNeitherAUserCopyDuringTranscriptionNorOneDuringTheWrite() {
    let pasteboard = FakePasteboard()
    pasteboard.seedString("old clipboard")
    let service = PasteboardService(
      pasteboard: pasteboard, destinationProvider: destination,
      pasteAction: { _ in
        Issue.record("Paste must skip a clipboard it no longer owns")
        return true
      })
    let target = service.captureDestination()
    pasteboard.simulateExternalCopy("copy during transcription")
    #expect(service.copyAndPaste("dictation", to: target) == .copyRequired(.clipboardChanged))
    #expect(pasteboard.currentString == "copy during transcription")

    pasteboard.onWrite = { [weak pasteboard] in
      pasteboard?.simulateExternalCopy("copy during write")
    }
    #expect(
      service.copyAndPaste("dictation", to: service.captureDestination())
        == .copyRequired(.clipboardChanged))
    #expect(pasteboard.currentString == "copy during write")
  }

  @Test func failedWriteRestoresPriorClipboardAndReportsCopyFallback() {
    let pasteboard = FakePasteboard()
    pasteboard.seedString("old clipboard")
    pasteboard.writeSucceeds = false
    let service = PasteboardService(
      pasteboard: pasteboard, destinationProvider: destination,
      pasteAction: { _ in
        Issue.record("Paste must skip a failed write")
        return true
      })
    #expect(
      service.copyAndPaste("dictation", to: service.captureDestination())
        == .copyRequired(.clipboardWriteFailed))
    #expect(pasteboard.currentString == "old clipboard")
  }

  private func destination(_ changeCount: Int) -> PasteDestination? {
    PasteDestination(processID: 42, clipboardChangeCount: changeCount) { true }
  }
}

private final class FakePasteboard: PasteboardAccess {
  private(set) var changeCount: Int = 0
  private var snapshot: PasteboardSnapshot?
  var writeSucceeds = true
  var onWrite: (() -> Void)?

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

  func setString(_ text: String) -> PasteboardWrite {
    snapshot = writeSucceeds ? Self.snapshot(for: text) : nil
    changeCount += 1
    let ownership = changeCount
    onWrite?()
    return PasteboardWrite(changeCount: ownership, succeeded: writeSucceeds)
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
