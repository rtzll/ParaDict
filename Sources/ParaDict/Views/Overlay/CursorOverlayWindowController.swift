import AppKit
import SwiftUI

@MainActor
private enum OverlayCanvas {
  static let margin: CGFloat = 120
  static let overlaySize = RecordingOverlayView.expandedSize
  static let canvasSize = CGSize(
    width: overlaySize.width + margin * 2,
    height: overlaySize.height + margin * 2
  )
  static func overlayFrame(isCompact: Bool) -> CGRect {
    let size = isCompact ? RecordingOverlayView.compactSize : overlaySize
    return CGRect(
      x: margin, y: margin + overlaySize.height - size.height,
      width: size.width, height: size.height)
  }
}

@MainActor
@Observable
final class RecordingOverlayModel {
  var state: RecordingState = .idle
  var duration: TimeInterval = 0
  var meterLevel: Double = 0
  var partialTranscript: String = ""
  var overlayStatus: OverlayStatus? = nil
  var overlayHint: OverlayHint? = nil
  var isCompact = false
  var tetherAnchor = CGPoint.zero
  var tetherEndpoint = CGPoint.zero
  var tetherStrength: CGFloat = 0
}

private struct CursorTetherView: View {
  let anchor: CGPoint
  let endpoint: CGPoint
  let strength: CGFloat

  var body: some View {
    Canvas { context, _ in
      guard strength > 0.001 else { return }

      let delta = CGVector(dx: endpoint.x - anchor.x, dy: endpoint.y - anchor.y)
      let rawLength = sqrt(delta.dx * delta.dx + delta.dy * delta.dy)
      guard rawLength > 1 else { return }

      let unit = CGVector(dx: delta.dx / rawLength, dy: delta.dy / rawLength)
      let nominalLength: CGFloat = 33
      let overshoot = max(0, rawLength - nominalLength)
      let resistedOvershoot = (overshoot * 72 * 0.55) / (72 + 0.55 * overshoot)
      let visibleLength = min(rawLength, nominalLength + resistedOvershoot)
      let visibleEndpoint = CGPoint(
        x: anchor.x + unit.dx * visibleLength,
        y: anchor.y + unit.dy * visibleLength
      )
      let midpoint = CGPoint(
        x: (anchor.x + visibleEndpoint.x) / 2,
        y: (anchor.y + visibleEndpoint.y) / 2
      )
      let bend = min(4, visibleLength * 0.05) * strength
      let control = CGPoint(
        x: midpoint.x - unit.dy * bend,
        y: midpoint.y + unit.dx * bend
      )

      var path = Path()
      path.move(to: anchor)
      path.addQuadCurve(to: visibleEndpoint, control: control)

      let opacity = Double(strength) * 0.26
      context.stroke(
        path,
        with: .linearGradient(
          Gradient(colors: [
            Color.white.opacity(opacity),
            Color.white.opacity(opacity * 0.12),
          ]),
          startPoint: anchor,
          endPoint: visibleEndpoint
        ),
        style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)
      )
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

private struct OverlayHost: View {
  @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
  let model: RecordingOverlayModel

  var body: some View {
    ZStack(alignment: .topLeading) {
      CursorTetherView(
        anchor: model.tetherAnchor,
        endpoint: model.tetherEndpoint,
        strength: accessibilityReduceMotion ? 0 : model.tetherStrength
      )
      .frame(width: OverlayCanvas.canvasSize.width, height: OverlayCanvas.canvasSize.height)

      RecordingOverlayView(
        state: model.state,
        duration: model.duration,
        meterLevel: model.meterLevel,
        partialTranscript: model.partialTranscript,
        overlayStatus: model.overlayStatus,
        overlayHint: model.overlayHint,
        isCompact: model.isCompact && !accessibilityReduceMotion
      )
      .frame(
        width: OverlayCanvas.overlaySize.width,
        height: OverlayCanvas.overlaySize.height,
        alignment: .bottomLeading
      )
      .offset(x: OverlayCanvas.margin, y: OverlayCanvas.margin)
    }
    .frame(width: OverlayCanvas.canvasSize.width, height: OverlayCanvas.canvasSize.height)
  }
}

@MainActor
final class CursorOverlayWindowController: Sendable {
  private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }

  private let panelOffset = NSPoint(x: 20, y: 26)
  private let edgePadding: CGFloat = 10
  private let springResponse: TimeInterval = 0.22
  private let snapThreshold: CGFloat = 0.5
  private let snapVelocityThreshold: CGFloat = 4

  private let model = RecordingOverlayModel()
  private var panel: OverlayPanel?
  private var globalMouseMonitor: Any?
  private var localMouseMonitor: Any?
  private var animationTimer: Timer?
  private var lastAnimationTimestamp: TimeInterval?
  private var currentVelocity = CGVector.zero
  private var currentOrigin: NSPoint?
  private var cursorMotion = OverlayPlacement.CursorMotion()
  private let canvasSize = NSSize(
    width: OverlayCanvas.canvasSize.width,
    height: OverlayCanvas.canvasSize.height
  )

  func update(_ snapshot: OverlaySnapshot) {
    switch snapshot.state {
    case .recording, .processing:
      applyContent(snapshot)
      show()
    case .error:
      applyContent(snapshot)
      show()
    case .idle:
      if snapshot.status != nil {
        applyContent(snapshot)
        show()
      } else {
        hide()
      }
    }
  }

  func hide() {
    stopFollowingCursor()
    panel?.orderOut(nil)
    currentOrigin = nil
  }

  private func show() {
    if panel == nil { createPanel() }
    guard let panel else { return }
    positionAtCursorIfNeeded()
    if !panel.isVisible { panel.orderFrontRegardless() }

    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      stopFollowingCursor()
    } else {
      startFollowingCursor()
    }
  }

  private func createPanel() {
    let panel = OverlayPanel(
      contentRect: NSRect(origin: .zero, size: canvasSize),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.level = .statusBar
    panel.animationBehavior = .none
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.appearance = NSAppearance(named: .darkAqua)
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

    let hostingView = NSHostingView(rootView: OverlayHost(model: model))
    hostingView.frame = NSRect(origin: .zero, size: canvasSize)
    hostingView.appearance = NSAppearance(named: .darkAqua)
    panel.contentView = hostingView

    self.panel = panel
  }

  private func applyContent(_ snapshot: OverlaySnapshot) {
    model.state = snapshot.state
    model.duration = snapshot.duration
    model.meterLevel = snapshot.meterLevel
    model.partialTranscript = snapshot.partialTranscript
    model.overlayStatus = snapshot.status
    model.overlayHint = snapshot.hint
    if model.isCompact, !supportsCursorEffects {
      resetCursorMotion(at: NSEvent.mouseLocation)
    }
  }

  // MARK: - Cursor following

  private func startFollowingCursor() {
    if globalMouseMonitor == nil {
      globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) {
        [weak self] _ in
        Task { @MainActor [weak self] in
          self?.cursorDidMove()
        }
      }
    }
    if localMouseMonitor == nil {
      localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) {
        [weak self] event in
        Task { @MainActor [weak self] in
          self?.cursorDidMove()
        }
        return event
      }
    }
  }

  private func stopFollowingCursor() {
    if let monitor = globalMouseMonitor {
      NSEvent.removeMonitor(monitor)
      globalMouseMonitor = nil
    }
    if let monitor = localMouseMonitor {
      NSEvent.removeMonitor(monitor)
      localMouseMonitor = nil
    }
    stopAnimating()
    currentVelocity = .zero
    resetCursorMotion()
    setTetherHidden()
  }

  private func cursorDidMove() {
    guard panel?.isVisible == true else { return }
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      stopFollowingCursor()
    } else {
      ensureAnimating()
    }
  }

  private func ensureAnimating() {
    guard animationTimer == nil else { return }
    lastAnimationTimestamp = ProcessInfo.processInfo.systemUptime
    let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) {
      [weak self] _ in
      Task { @MainActor [weak self] in
        self?.tickAnimation()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    animationTimer = timer
  }

  private func tickAnimation() {
    guard let panel, panel.isVisible else {
      stopAnimating()
      return
    }
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      stopFollowingCursor()
      return
    }

    let timestamp = ProcessInfo.processInfo.systemUptime
    let elapsed = timestamp - (lastAnimationTimestamp ?? timestamp)
    lastAnimationTimestamp = timestamp

    let cursor = NSEvent.mouseLocation
    updateCompactness(cursor: cursor, timestamp: timestamp, elapsed: elapsed)
    let target = targetOrigin(for: cursor)
    let step = OverlayPlacement.criticallyDampedSpringStep(
      current: currentOrigin ?? target,
      target: target,
      velocity: currentVelocity,
      response: springResponse,
      elapsed: min(max(elapsed, 1.0 / 240.0), 1.0 / 30.0)
    )
    if currentOrigin != step.origin {
      panel.setFrameOrigin(step.origin)
      currentOrigin = step.origin
    }
    currentVelocity = step.velocity

    let remainingDistance = distance(from: step.origin, to: target)
    updateTether(
      panelOrigin: step.origin,
      cursor: cursor,
      lag: remainingDistance
    )
    let speed = sqrt(
      step.velocity.dx * step.velocity.dx + step.velocity.dy * step.velocity.dy
    )
    if remainingDistance < snapThreshold, speed < snapVelocityThreshold {
      if currentOrigin != target {
        panel.setFrameOrigin(target)
        currentOrigin = target
      }
      currentVelocity = .zero
      setTetherHidden()
      if !model.isCompact {
        stopAnimating()
      }
    }
  }

  private func stopAnimating() {
    animationTimer?.invalidate()
    animationTimer = nil
    lastAnimationTimestamp = nil
  }

  private func updateCompactness(cursor: NSPoint, timestamp: TimeInterval, elapsed: TimeInterval) {
    guard supportsCursorEffects else {
      resetCursorMotion(at: cursor)
      return
    }
    let isCompact = cursorMotion.sample(at: cursor, timestamp: timestamp, elapsed: elapsed)
    guard model.isCompact != isCompact else { return }

    let animation =
      isCompact
      ? Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
      : Animation.timingCurve(0.65, 0, 0.35, 1, duration: 0.24)
    withAnimation(animation) {
      model.isCompact = isCompact
    }
  }

  private func resetCursorMotion(at cursor: NSPoint? = nil) {
    cursorMotion.reset(at: cursor)
    if model.isCompact {
      model.isCompact = false
    }
  }

  private func positionAtCursorIfNeeded() {
    guard currentOrigin == nil else { return }
    positionAtCursor()
  }

  private func positionAtCursor() {
    let cursor = NSEvent.mouseLocation
    let origin = targetOrigin(for: cursor)
    currentOrigin = origin
    currentVelocity = .zero
    lastAnimationTimestamp = nil
    panel?.setFrameOrigin(origin)
    resetCursorMotion(at: cursor)
    setTetherHidden()
  }

  private func distance(from start: NSPoint, to end: NSPoint) -> CGFloat {
    let deltaX = end.x - start.x
    let deltaY = end.y - start.y
    return sqrt(deltaX * deltaX + deltaY * deltaY)
  }

  private func updateTether(
    panelOrigin: NSPoint,
    cursor: NSPoint,
    lag: CGFloat
  ) {
    guard supportsCursorEffects else {
      setTetherHidden()
      return
    }

    let strength = min(max((lag - 5) / 48, 0), 1)
    guard strength > 0 else {
      setTetherHidden()
      return
    }

    let rawEndpoint = CGPoint(
      x: cursor.x - panelOrigin.x,
      y: canvasSize.height - (cursor.y - panelOrigin.y)
    )
    let overlayFrame = OverlayCanvas.overlayFrame(isCompact: model.isCompact)
    guard !overlayFrame.contains(rawEndpoint) else {
      setTetherHidden()
      return
    }

    let endpoint = CGPoint(
      x: min(max(rawEndpoint.x, 2), canvasSize.width - 2),
      y: min(max(rawEndpoint.y, 2), canvasSize.height - 2)
    )
    let anchor = CGPoint(
      x: min(max(rawEndpoint.x, overlayFrame.minX), overlayFrame.maxX),
      y: min(max(rawEndpoint.y, overlayFrame.minY), overlayFrame.maxY)
    )

    model.tetherAnchor = anchor
    model.tetherEndpoint = endpoint
    model.tetherStrength = strength
  }

  private func setTetherHidden() {
    guard model.tetherStrength != 0 else { return }
    model.tetherStrength = 0
  }

  private var supportsCursorEffects: Bool {
    guard model.overlayStatus == nil, model.overlayHint == nil else { return false }
    switch model.state {
    case .recording, .processing:
      return true
    case .idle, .error:
      return false
    }
  }

  private func targetOrigin(for mouseLocation: NSPoint) -> NSPoint {
    guard let screen = screen(containing: mouseLocation) ?? NSScreen.main ?? NSScreen.screens.first
    else {
      return currentOrigin ?? .zero
    }
    let overlayOrigin = OverlayPlacement.initialOrigin(
      cursor: mouseLocation,
      size: NSSize(
        width: OverlayCanvas.overlaySize.width,
        height: OverlayCanvas.overlaySize.height
      ),
      visibleFrame: screen.visibleFrame,
      offset: panelOffset,
      edgePadding: edgePadding
    )
    return NSPoint(
      x: overlayOrigin.x - OverlayCanvas.margin,
      y: overlayOrigin.y - OverlayCanvas.margin
    )
  }

  private func screen(containing point: NSPoint) -> NSScreen? {
    NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
  }
}
