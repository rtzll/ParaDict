import AppKit
import Testing

@testable import ParaDict

struct OverlayPlacementTests {
  private let visibleFrame = NSRect(x: 0, y: 0, width: 1000, height: 800)
  private let offset = NSPoint(x: 20, y: 26)

  @Test func initialPlacementUsesTheCursorAsAStableAnchor() {
    let origin = OverlayPlacement.initialOrigin(
      cursor: NSPoint(x: 100, y: 100),
      size: NSSize(width: 340, height: 124),
      visibleFrame: visibleFrame,
      offset: offset,
      edgePadding: 10
    )

    #expect(origin == NSPoint(x: 120, y: 126))
  }

  @Test func initialPlacementStaysInsideTheVisibleScreen() {
    let origin = OverlayPlacement.initialOrigin(
      cursor: NSPoint(x: 900, y: 750),
      size: NSSize(width: 340, height: 124),
      visibleFrame: visibleFrame,
      offset: offset,
      edgePadding: 10
    )

    #expect(origin == NSPoint(x: 650, y: 666))
  }

  @Test func resizingKeepsTheExistingAnchorWhenItStillFits() {
    let origin = OverlayPlacement.clampedOrigin(
      NSPoint(x: 120, y: 126),
      size: NSSize(width: 340, height: 124),
      visibleFrame: visibleFrame,
      edgePadding: 10
    )

    #expect(origin == NSPoint(x: 120, y: 126))
  }

  @Test func resizingReclampsOnlyAsMuchAsTheScreenEdgeRequires() {
    let origin = OverlayPlacement.clampedOrigin(
      NSPoint(x: 820, y: 720),
      size: NSSize(width: 340, height: 124),
      visibleFrame: visibleFrame,
      edgePadding: 10
    )

    #expect(origin == NSPoint(x: 650, y: 666))
  }

  @Test func cursorFollowingPreservesVelocityWhileSettlingTowardTheCursor() {
    let step = OverlayPlacement.criticallyDampedSpringStep(
      current: NSPoint(x: 100, y: 200),
      target: NSPoint(x: 200, y: 300),
      velocity: .zero,
      response: 0.28,
      elapsed: 1.0 / 60.0
    )

    #expect(step.origin.x > 100 && step.origin.x < 200)
    #expect(step.origin.y > 200 && step.origin.y < 300)
    #expect(step.velocity.dx > 0)
    #expect(step.velocity.dy > 0)
  }

  @Test func collapseRequiresFastCursorTravel() {
    var motion = OverlayPlacement.CursorMotion()
    let frame: TimeInterval = 1.0 / 60.0
    motion.reset(at: .zero)

    let slow = motion.sample(at: NSPoint(x: 4, y: 0), timestamp: frame, elapsed: frame)
    let fast = motion.sample(at: NSPoint(x: 30, y: 0), timestamp: 2 * frame, elapsed: frame)

    #expect(!slow)
    #expect(fast)
  }

  @Test func movingAgainDelaysExpansionButPointerJitterDoesNot() {
    var motion = OverlayPlacement.CursorMotion()
    let frame: TimeInterval = 1.0 / 60.0
    let first = NSPoint(x: 30, y: 0)
    let second = NSPoint(x: 36, y: 0)
    motion.reset(at: .zero)

    let collapsed = motion.sample(at: first, timestamp: 0.02, elapsed: frame)
    let stillCompact = motion.sample(at: second, timestamp: 0.3, elapsed: frame)
    let beforeSettle = motion.sample(at: second, timestamp: 0.6, elapsed: frame)
    let afterSettle = motion.sample(at: NSPoint(x: 37, y: 0), timestamp: 0.63, elapsed: frame)

    #expect(collapsed)
    #expect(stillCompact)
    #expect(beforeSettle)
    #expect(!afterSettle)
  }

  @Test func resettingCursorMotionStartsExpanded() {
    var motion = OverlayPlacement.CursorMotion()
    let frame: TimeInterval = 1.0 / 60.0
    let location = NSPoint(x: 30, y: 0)
    motion.reset(at: .zero)
    let collapsed = motion.sample(at: location, timestamp: 0.02, elapsed: frame)

    motion.reset(at: location)
    let expanded = motion.sample(at: location, timestamp: 0.04, elapsed: frame)

    #expect(collapsed)
    #expect(!expanded)
  }
}
