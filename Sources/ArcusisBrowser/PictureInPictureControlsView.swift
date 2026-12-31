// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// Shaar's controls over Chromium's picture-in-picture video. The view fills the video
/// window: buttons fade in while the pointer is over it, the interior moves the window and
/// the border resizes it. A tucked window shows only a restore strip.
@MainActor
final class PictureInPictureControlsView: NSView {
  enum Control: String, CaseIterable {
    case backToTab = "back-to-tab"
    case minimize, enlarge, close
    case previous, next, microphone, camera, hangUp

    var action: PictureInPictureAction? {
      switch self {
      case .previous: .previous
      case .next: .next
      case .microphone: .microphone
      case .camera: .camera
      case .hangUp: .hangUp
      default: nil
      }
    }
    case skipBack = "skip-back"
    case playPause = "play-pause"
    case skipForward = "skip-forward"
    case restore
  }

  enum Gesture {
    case began(PictureInPictureGeometry.Edges)
    /// Pointer travel since the gesture began, in screen points.
    case changed(CGSize)
    case ended
  }

  struct Presentation: Equatable {
    var isPlaying = true
    var isLive = false
    var isTucked = false
    var tuckedLeft = false
    var enlarged = false
    var actions: Set<PictureInPictureAction> = []
    var clock: PictureInPictureClock?
    var microphoneOn: Bool?
    var cameraOn: Bool?
  }

  let timeline = PictureInPictureTimeline(frame: .zero)
  var onSeek: ((Double) -> Void)? {
    didSet { timeline.onSeek = onSeek }
  }
  private var hovering = false
  var onControl: ((Control) -> Void)?
  var onGesture: ((Gesture) -> Void)?
  var presentation = Presentation() {
    didSet { if presentation != oldValue { applyPresentation() } }
  }
  /// Whether the buttons show, as they do while the pointer is over the window.
  private(set) var controlsShown = false

  private var buttons: [Control: NSButton] = [:]
  private let controls = VideoBarBackdrop(frame: .zero)
  private var gestureStart: CGPoint?

  override init(frame: NSRect) {
    super.init(frame: frame)
    controls.alphaValue = 0
    addSubview(controls)
    controls.addSubview(timeline)
    for control in Control.allCases {
      let button = makeButton(control)
      buttons[control] = button
      (control == .restore ? self : controls).addSubview(button)
    }
    applyPresentation()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The button for a control, for verification.
  func button(_ control: Control) -> NSButton? { buttons[control] }

  /// Controls a person can use in the current presentation.
  var availableControls: Set<Control> {
    Set(Control.allCases.filter { buttons[$0]?.isHiddenOrHasHiddenAncestor == false })
  }

  func setControlsShown(_ shown: Bool, animated: Bool = true) {
    guard controlsShown != shown, !presentation.isTucked || !shown else { return }
    controlsShown = shown
    let alpha: CGFloat = shown ? 1 : 0
    guard animated else {
      controls.alphaValue = alpha
      return
    }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.15
      controls.animator().alphaValue = alpha
    }
  }

  override func layout() {
    super.layout()
    controls.frame = bounds
    let corners = Self.cornerFrames(
      width: bounds.width, rightToLeft: BrowserLanguage.currentLaunchLanguage.isRightToLeft)
    layoutCorner(.backToTab, x: corners.backToTab)
    layoutCorner(.close, x: corners.close)
    layoutCorner(.minimize, x: corners.minimize)
    layoutCorner(.enlarge, x: corners.enlarge)
    layoutBar()
    buttons[.restore]?.frame = restoreFrame
  }

  static func cornerFrames(width: CGFloat, rightToLeft: Bool) -> (
    backToTab: CGFloat, minimize: CGFloat, close: CGFloat, enlarge: CGFloat
  ) {
    let trailing = width - 8 - 28
    let middle = trailing - 4 - 28
    return rightToLeft
      ? (
        backToTab: trailing, minimize: width - middle - 28, close: width - trailing - 28,
        enlarge: width - middle + 4
      )
      : (backToTab: 8, minimize: middle, close: trailing, enlarge: middle - 32)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas { removeTrackingArea(area) }
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
        owner: self))
  }

  override func mouseEntered(with event: NSEvent) { enter() }

  private func enter() {
    if !hovering {
      hovering = true
      updateTimeline()
    }
    setControlsShown(true)
  }

  private func updateTimeline() {
    let active = !presentation.isLive && !presentation.isTucked
    timeline.update(active ? presentation.clock : nil, hovering: hovering)
  }
  override func mouseExited(with event: NSEvent) {
    hovering = false
    updateTimeline()
    setControlsShown(false)
    NSCursor.arrow.set()
  }

  override func mouseMoved(with event: NSEvent) {
    enter()
    cursor(for: edges(of: event)).set()
  }

  func resetInteraction() {
    hovering = false
    gestureStart = nil
    setControlsShown(false, animated: false)
    updateTimeline()
  }

  override var needsPanelToBecomeKey: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 49 && !presentation.isTucked {
      onControl?(.playPause)
    } else if event.keyCode == 48 {
      setControlsShown(true)
      window?.selectNextKeyView(self)
    } else {
      super.keyDown(with: event)
    }
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    if presentation.isTucked {
      onControl?(.restore)
      return
    }
    window?.makeFirstResponder(self)
    gestureStart = screenLocation(of: event)
    onGesture?(.began(edges(of: event)))
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start = gestureStart else { return }
    let location = screenLocation(of: event)
    onGesture?(.changed(CGSize(width: location.x - start.x, height: location.y - start.y)))
  }

  override func mouseUp(with event: NSEvent) {
    guard gestureStart != nil else { return }
    gestureStart = nil
    onGesture?(.ended)
  }

  private func applyPresentation() {
    let tucked = presentation.isTucked
    if tucked {
      hovering = false
      setControlsShown(false, animated: false)
    }
    updateTimeline()
    controls.isHidden = tucked
    buttons[.restore]?.isHidden = !tucked
    layoutBar()
    let enlarged = presentation.enlarged
    setSymbol(
      .enlarge,
      enlarged ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
      label: PanelsL10n.string(enlarged ? "Restore size" : "Enlarge"))
    updateDevice(
      .microphone, active: presentation.microphoneOn, symbol: "mic",
      name: "Microphone", enable: "Microphone muted. Unmute microphone", disable: "Mute microphone")
    updateDevice(
      .camera, active: presentation.cameraOn, symbol: "video",
      name: "Camera", enable: "Camera off. Turn on camera", disable: "Turn off camera")
    let restore = presentation.tuckedLeft ? "chevron.right" : "chevron.left"
    setSymbol(.restore, restore, label: PanelsL10n.string("Restore Picture in Picture"))
    let playing = presentation.isPlaying
    setSymbol(
      .playPause, playing ? "pause.fill" : "play.fill",
      label: PanelsL10n.string(playing ? "Pause" : "Play"))
    needsLayout = true
  }

  private func layoutCorner(_ control: Control, x: CGFloat) {
    buttons[control]?.frame = NSRect(x: x, y: bounds.height - 8 - 28, width: 28, height: 28)
  }

  private func updateDevice(
    _ control: Control, active: Bool?, symbol: String,
    name: String, enable: String, disable: String
  ) {
    let label = active.map { $0 ? disable : enable } ?? name
    setSymbol(
      control, symbol + (active == false ? ".slash.fill" : ".fill"),
      label: PanelsL10n.string(label))
  }

  private func layoutBar() {
    let width = bounds.width
    let size = min(40, max(24, (bounds.height - 70) / 2), max(0, (width - 16) / 4))
    let offered: [Control] = [.previous, .next, .microphone, .camera, .hangUp]
    for control in offered {
      guard let action = control.action else { continue }
      buttons[control]?.isHidden = !presentation.actions.contains(action)
    }
    let calls = visible([.microphone, .camera, .hangUp])
    let tracks = visible([.previous, .next])
    let skips = !presentation.isLive && width >= max(216, 16 + CGFloat(tracks.count + 3) * size)
    buttons[.skipBack]?.isHidden = !skips
    buttons[.skipForward]?.isHidden = !skips
    if width < 180 && tracks.count == 2 {
      buttons[.previous]?.isHidden = true
      buttons[.next]?.isHidden = true
    }
    let transport = visible([.previous, .skipBack, .playPause, .skipForward, .next])
    let gap = calls.contains(.hangUp) ? Self.hangUpGap : 0
    let split = !calls.isEmpty && CGFloat(transport.count + calls.count) * size + 16 + gap > width
    layoutRow(split ? transport : transport + calls, size: size, y: 7)
    if split { layoutRow(calls, size: size, y: 7 + size) }
    let y = 7 + size * (split ? 2 : 1)
    controls.barHeight = y + (timeline.isHidden ? 0 : 22)
    timeline.frame = NSRect(x: 10, y: y, width: max(0, width - 20), height: 22)
  }

  private func visible(_ row: [Control]) -> [Control] {
    row.filter { buttons[$0]?.isHidden == false }
  }

  private static let hangUpGap: CGFloat = 12

  private func layoutRow(_ row: [Control], size: CGFloat, y: CGFloat) {
    let count = CGFloat(row.count)
    let gap = row.last == .hangUp && row.count > 1 ? Self.hangUpGap : 0
    let spacing = min(size + 12, (bounds.width - 16 - size - gap) / max(1, count - 1))
    var x = bounds.midX - (size + (count - 1) * spacing + gap) / 2
    for control in row {
      if control == .hangUp { x += gap }
      buttons[control]?.frame = NSRect(x: x, y: y, width: size, height: size)
      x += spacing
    }
  }

  /// The strip left on screen by a tucked window.
  private var restoreFrame: NSRect {
    let width = PictureInPictureGeometry.tuckedWidth
    let x = presentation.tuckedLeft ? bounds.width - width : 0
    return NSRect(x: x, y: 0, width: width, height: bounds.height)
  }

  private func makeButton(_ control: Control) -> NSButton {
    var radius: CGFloat = isCorner(control) ? 6 : 0
    if control == .hangUp { radius = 20 }
    let button = ControlButton(fill: fill(control), cornerRadius: radius)
    button.target = self
    button.action = #selector(pressed(_:))
    button.title = ""
    button.isBordered = false
    button.imagePosition = .imageOnly
    button.contentTintColor = .white
    button.identifier = NSUserInterfaceItemIdentifier("pip-\(control.rawValue)")
    let (symbol, label) = Self.symbol(for: control)
    setSymbol(button, symbol, label: label, pointSize: pointSize(control))
    return button
  }

  private func isCorner(_ control: Control) -> Bool {
    [.backToTab, .minimize, .enlarge, .close].contains(control)
  }

  private func fill(_ control: Control) -> NSColor? {
    if control == .restore { return NSColor.black.withAlphaComponent(0.55) }
    if control == .hangUp { return NSColor(srgbRed: 0.8, green: 0.08, blue: 0.13, alpha: 1) }
    return isCorner(control) ? NSColor.black.withAlphaComponent(0.64) : nil
  }

  private func pointSize(_ control: Control) -> CGFloat {
    if control == .hangUp { return 17 }
    return isCorner(control) || control == .restore ? 13 : 24
  }

  private static func symbol(for control: Control) -> (String, String) {
    switch control {
    case .backToTab: ("pip.exit", PanelsL10n.string("Back to Tab"))
    case .previous: ("backward.end.fill", PanelsL10n.string("Previous track"))
    case .next: ("forward.end.fill", PanelsL10n.string("Next track"))
    case .enlarge: ("arrow.up.left.and.arrow.down.right", PanelsL10n.string("Enlarge"))
    case .microphone: ("mic.fill", PanelsL10n.string("Microphone"))
    case .camera: ("video.fill", PanelsL10n.string("Camera"))
    case .hangUp: ("phone.down.fill", PanelsL10n.string("Hang up"))
    case .minimize: ("minus", PanelsL10n.string("Minimize"))
    case .close: ("xmark", PanelsL10n.string("Close"))
    case .skipBack: ("gobackward.10", PanelsL10n.string("Skip Back 10 Seconds"))
    case .playPause: ("pause.fill", PanelsL10n.string("Pause"))
    case .skipForward: ("goforward.10", PanelsL10n.string("Skip Forward 10 Seconds"))
    case .restore: ("chevron.left", PanelsL10n.string("Restore Picture in Picture"))
    }
  }

  private func setSymbol(_ control: Control, _ symbol: String, label: String) {
    guard let button = buttons[control] else { return }
    setSymbol(button, symbol, label: label, pointSize: pointSize(control))
  }

  private func setSymbol(_ button: NSButton, _ symbol: String, label: String, pointSize: CGFloat) {
    let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
      .withSymbolConfiguration(configuration)
    button.toolTip = label
    button.setAccessibilityLabel(label)
  }

  @objc private func pressed(_ sender: NSButton) {
    guard let control = buttons.first(where: { $0.value === sender })?.key else { return }
    onControl?(control)
  }

  private func edges(of event: NSEvent) -> PictureInPictureGeometry.Edges {
    PictureInPictureGeometry.edges(
      at: convert(event.locationInWindow, from: nil), in: bounds.size)
  }

  private func screenLocation(of event: NSEvent) -> CGPoint {
    window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
  }

  private func cursor(for edges: PictureInPictureGeometry.Edges) -> NSCursor {
    guard let position = Self.framePosition(edges) else { return .arrow }
    return .frameResize(position: position, directions: .all)
  }

  private static func framePosition(_ edges: PictureInPictureGeometry.Edges)
    -> NSCursor.FrameResizePosition?
  {
    switch edges {
    case [.top, .left]: .topLeft
    case [.top, .right]: .topRight
    case [.bottom, .left]: .bottomLeft
    case [.bottom, .right]: .bottomRight
    case .top: .top
    case .bottom: .bottom
    case .left: .left
    case .right: .right
    default: nil
    }
  }
}

/// Keep the center of the video clear and shade only the transport area.
private final class VideoBarBackdrop: NSView {
  var barHeight: CGFloat = 0 {
    didSet { if oldValue != barHeight { needsDisplay = true } }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard alphaValue > 0.01 else { return nil }
    return super.hitTest(point)
  }

  override func draw(_ dirtyRect: NSRect) {
    let bottom = NSColor.black.withAlphaComponent(0.78)
    let edge = NSColor.black.withAlphaComponent(0.61)
    let bar = NSRect(x: 0, y: 0, width: bounds.width, height: barHeight)
    NSGradient(starting: bottom, ending: edge)?.draw(in: bar, angle: 90)
    let fade = NSRect(x: 0, y: barHeight, width: bounds.width, height: min(44, bounds.height * 0.2))
    NSGradient(starting: edge, ending: .clear)?.draw(in: fade, angle: 90)
  }
}

/// A borderless symbol button over an optional rounded fill.
private final class ControlButton: NSButton {
  override var acceptsFirstResponder: Bool { true }
  private let fill: NSColor?
  private let cornerRadius: CGFloat

  init(fill: NSColor?, cornerRadius: CGFloat) {
    self.fill = fill
    self.cornerRadius = cornerRadius
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func draw(_ dirtyRect: NSRect) {
    if let fill {
      fill.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
    }
    super.draw(dirtyRect)
  }
}
