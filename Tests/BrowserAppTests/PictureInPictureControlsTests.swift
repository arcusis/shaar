// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserTestSupport
import XCTest

@testable import ArcusisBrowser

/// Geometry, presentation and commands of Shaar's picture-in-picture controls. Windows stay
/// transparent and are never ordered on screen by the tests.
@MainActor
final class PictureInPictureControlsTests: XCTestCase {
  private typealias Geometry = PictureInPictureGeometry
  private let root = URL(fileURLWithPath: "/tmp/shaar-pip-controls", isDirectory: true)

  func testEdgesNearTheBorderResizeAndTheInteriorMoves() {
    let size = CGSize(width: 320, height: 180)
    XCTAssertEqual(Geometry.edges(at: CGPoint(x: 160, y: 90), in: size), [])
    XCTAssertEqual(Geometry.edges(at: CGPoint(x: 2, y: 90), in: size), .left)
    XCTAssertEqual(Geometry.edges(at: CGPoint(x: 318, y: 2), in: size), [.right, .bottom])
    XCTAssertEqual(Geometry.edges(at: CGPoint(x: 3, y: 178), in: size), [.left, .top])
  }

  func testCornerResizeKeepsShapeAndOppositeCorner() {
    let frame = CGRect(x: 100, y: 100, width: 320, height: 180)
    let resized = Geometry.resized(
      frame, edges: [.right, .bottom], by: CGSize(width: 64, height: -10),
      minimum: CGSize(width: 284, height: 160), maximum: CGSize(width: 1536, height: 803))
    XCTAssertEqual(resized.width, 384, accuracy: 0.001)
    XCTAssertEqual(resized.width / resized.height, frame.width / frame.height, accuracy: 0.001)
    XCTAssertEqual(resized.minX, frame.minX)
    XCTAssertEqual(resized.maxY, frame.maxY, accuracy: 0.001)
  }

  func testLeftEdgeResizeAnchorsTheRightEdgeWithinLimits() {
    let frame = CGRect(x: 400, y: 100, width: 320, height: 180)
    let minimum = CGSize(width: 284, height: 160)
    let shrunk = Geometry.resized(
      frame, edges: .left, by: CGSize(width: 200, height: 0), minimum: minimum,
      maximum: CGSize(width: 1536, height: 803))
    XCTAssertEqual(shrunk.width, 284.4444, accuracy: 0.01, "clamped by the minimum height")
    XCTAssertEqual(shrunk.maxX, frame.maxX, accuracy: 0.001)
    let grown = Geometry.resized(
      frame, edges: .left, by: CGSize(width: -2000, height: 0), minimum: minimum,
      maximum: CGSize(width: 1536, height: 803))
    XCTAssertEqual(grown.width, 1427.5556, accuracy: 0.01, "clamped by the maximum height")
  }

  func testTuckLeavesAStripAtTheNearerSide() {
    let screen = CGRect(x: 0, y: 46, width: 1920, height: 1004)
    let right = Geometry.tucked(CGRect(x: 1500, y: 80, width: 356, height: 200), in: screen)
    XCTAssertEqual(right.intersection(screen).width, Geometry.tuckedWidth)
    XCTAssertEqual(right.minX, screen.maxX - Geometry.tuckedWidth)
    let left = Geometry.tucked(CGRect(x: 40, y: 80, width: 356, height: 200), in: screen)
    XCTAssertEqual(left.intersection(screen).width, Geometry.tuckedWidth)
    XCTAssertEqual(left.maxX, screen.minX + Geometry.tuckedWidth)
  }

  func testMovingIntoTheScreenKeepsAFrameThatFits() {
    let screen = CGRect(x: 0, y: 60, width: 1024, height: 678)
    let fits = CGRect(x: 728, y: 72, width: 284, height: 160)
    XCTAssertEqual(Geometry.moved(fits, into: screen), fits)
    let behindDock = CGRect(x: 727, y: 13, width: 284, height: 160)
    XCTAssertEqual(
      Geometry.moved(behindDock, into: screen), CGRect(x: 727, y: 72, width: 284, height: 160))
    let besideDock = CGRect(x: 0, y: 60, width: 950, height: 678)
    XCTAssertEqual(
      Geometry.moved(fits, into: besideDock), CGRect(x: 654, y: 72, width: 284, height: 160))
  }

  func testPresentationOffersSkippingOnlyWithADuration() {
    let view = PictureInPictureControlsView(frame: NSRect(x: 0, y: 0, width: 356, height: 200))
    view.presentation = .init(isPlaying: true, isLive: false)
    XCTAssertEqual(
      view.availableControls,
      [.backToTab, .minimize, .enlarge, .close, .skipBack, .playPause, .skipForward])
    XCTAssertEqual(view.button(.playPause)?.accessibilityLabel(), "Pause")
    view.presentation = .init(isPlaying: false, isLive: true)
    XCTAssertEqual(view.availableControls, [.backToTab, .minimize, .enlarge, .close, .playPause])
    XCTAssertEqual(view.button(.playPause)?.accessibilityLabel(), "Play")
    view.presentation.isTucked = true
    XCTAssertEqual(view.availableControls, [.restore])
  }

  func testButtonsSendCommandsAndMinimizeTucksTheVideoWindow() throws {
    let video = transparentWindow()
    defer { video.close() }
    let controls = PictureInPictureControls(visibleFrameForWindow: { _ in
      CGRect(x: 0, y: 0, width: 1920, height: 1080)
    })
    var commands: [PictureInPictureControls.Command] = []
    controls.onCommand = { _, command in commands.append(command) }
    let tab = UUID()
    controls.attach(
      to: video, tabID: tab, video: PictureInPictureVideo(isPlaying: true, isLive: false))
    defer { controls.detach() }
    let panel = try XCTUnwrap(controls.panel)
    XCTAssertTrue(panel.parent === video)
    XCTAssertEqual(panel.alphaValue, 0, "controls follow the video window's transparency")

    for control: PictureInPictureControlsView.Control in [.playPause, .skipBack, .skipForward] {
      controls.view.button(control)?.performClick(nil)
    }
    XCTAssertEqual(commands, [.pause, .skip(-10), .skip(10)])

    let original = video.frame
    controls.view.button(.minimize)?.performClick(nil)
    XCTAssertNotEqual(video.frame, original)
    XCTAssertEqual(controls.view.availableControls, [.restore])
    controls.view.button(.restore)?.performClick(nil)
    XCTAssertEqual(video.frame, original)

    controls.view.button(.minimize)?.performClick(nil)
    controls.view.button(.close)?.performClick(nil)
    XCTAssertEqual(video.frame, original, "closing first returns a tucked window")
    XCTAssertEqual(commands.last, .close)
  }

  func testVideoMovesAboveTheDockWhenTheSpaceOrTheScreenAreaChanges() {
    for announce in [DockCase.announceSpace, DockCase.announceScreenArea] {
      let test = DockCase(video: transparentWindow())
      defer { test.end() }
      XCTAssertEqual(test.video.frame, test.start, "fullscreen: the whole screen is visible")
      announce(test)()
      XCTAssertEqual(test.video.frame, test.start, "the old screen area moves nothing")
      test.showDock()
      announce(test)()
      XCTAssertEqual(test.video.frame, test.aboveDock)
      XCTAssertEqual(test.controls.panel?.frame, test.aboveDock, "the controls follow")
    }
  }

  func testVideoMovesAboveTheDockWhenVisibleFrameSettlesAfterTransition() async throws {
    let test = DockCase(video: transparentWindow())
    defer { test.end() }
    test.announceSpace()
    XCTAssertEqual(test.video.frame, test.start, "the old screen area moves nothing")
    test.showDock()
    let cleared = await eventually(within: .seconds(1)) {
      test.video.frame == test.aboveDock && test.controls.panel?.frame == test.aboveDock
    }
    XCTAssertTrue(cleared, "bounded transition checkpoints must lift the video above the Dock")
  }

  func testVisibleFrameCachePreservesDockInsetAcrossFullscreenSpaces() {
    var cache = PictureInPictureControls.VisibleFrameCache()
    let full = CGRect(x: 0, y: 0, width: 1024, height: 768)
    let desktopWithDock = CGRect(x: 0, y: 58, width: 1024, height: 679)
    let desktopAutoHiddenDock = CGRect(x: 0, y: 0, width: 1024, height: 737)
    let otherDisplay = CGRect(x: 0, y: 0, width: 1440, height: 900)

    XCTAssertEqual(cache.resolve(frame: full, visibleFrame: desktopWithDock), desktopWithDock)
    XCTAssertEqual(
      cache.resolve(frame: full, visibleFrame: full), desktopWithDock,
      "fullscreen Space must keep the display's desktop Dock inset")
    XCTAssertEqual(
      cache.resolve(frame: full, visibleFrame: desktopAutoHiddenDock), desktopAutoHiddenDock)
    XCTAssertEqual(cache.resolve(frame: full, visibleFrame: full), desktopAutoHiddenDock)
    XCTAssertEqual(
      cache.resolve(frame: otherDisplay, visibleFrame: otherDisplay), otherDisplay,
      "different display sizes must not reuse another display's cached inset")
  }

  func testVideoThatOpensBehindTheDockMovesAtOnce() {
    let test = DockCase(video: transparentWindow(), dockShown: true)
    defer { test.end() }
    XCTAssertEqual(test.video.frame, test.aboveDock)
  }

  func testTuckedVideoStaysTuckedAndReturnsAboveTheDock() {
    let test = DockCase(video: transparentWindow())
    defer { test.end() }
    test.controls.minimize()
    let tucked = test.video.frame
    test.showDock()
    test.announceSpace()
    XCTAssertEqual(test.video.frame, tucked)
    test.controls.restore()
    XCTAssertEqual(test.video.frame, test.aboveDock)
  }

  func testVideoStaysWhereTheUserDragsIt() {
    let test = DockCase(video: transparentWindow())
    defer { test.end() }
    test.showDock()
    test.controls.view.onGesture?(.began([]))
    test.announceSpace()
    XCTAssertEqual(test.video.frame, test.start, "the pointer holds the video")
    test.controls.view.onGesture?(.changed(CGSize(width: -30, height: -5)))
    test.controls.view.onGesture?(.ended)
    let chosen = test.start.offsetBy(dx: -30, dy: -5)
    test.announceSpace()
    test.announceScreenArea()
    XCTAssertEqual(test.video.frame, chosen)
    test.controls.detach()
    test.attach()
    XCTAssertEqual(test.video.frame, chosen, "Chromium shows the same window again")
  }

  func testDetachedControlsLeaveTheVideoAlone() {
    let test = DockCase(video: transparentWindow())
    defer { test.end() }
    test.controls.detach()
    XCTAssertEqual(test.workspace.removals, 1, "nothing keeps listening for Space changes")
    test.showDock()
    test.announceSpace()
    test.announceScreenArea()
    XCTAssertEqual(test.video.frame, test.start)
  }

  func testPendingAttachmentStopsPollingWhenControlsDeinitialize() async throws {
    var lookups = 0
    weak var weakControls: PictureInPictureControls?
    do {
      let controls = PictureInPictureControls()
      weakControls = controls
      controls.attach(
        tabID: UUID(),
        finding: {
          lookups += 1
          return nil
        },
        video: { nil })
      await Task.yield()
      XCTAssertEqual(lookups, 1)
    }

    XCTAssertNil(weakControls)
    let lookupsAtDeinitialization = lookups
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(lookups, lookupsAtDeinitialization)
  }

  func testDetachBeforePendingAttachmentStartsPreventsLateReattach() async {
    let video = transparentWindow()
    defer { video.close() }
    let controls = PictureInPictureControls()
    let tab = UUID()

    controls.attach(tabID: tab, finding: { video }, video: { nil })
    controls.detach()
    await Task.yield()
    XCTAssertFalse(controls.isAttached)
    XCTAssertNil(controls.tabID)
  }

  func testDetachingBeforeAttachmentTaskStartsPreventsLateWindowAttachment() async {
    let video = transparentWindow()
    defer { video.close() }
    let controls = PictureInPictureControls()
    var findCount = 0

    controls.attach(
      tabID: UUID(),
      finding: {
        findCount += 1
        return video
      }, video: { nil })
    controls.detach()
    await Task.yield()

    XCTAssertEqual(findCount, 0)
    XCTAssertFalse(controls.isAttached)
    XCTAssertNil(controls.tabID)
  }

  func testDeallocatingControlsStopsPendingWindowPolling() async {
    var findCount = 0
    var controls: PictureInPictureControls? = PictureInPictureControls()
    weak let weakControls = controls

    controls?.attach(
      tabID: UUID(),
      finding: {
        findCount += 1
        return nil
      }, video: { nil })
    await Task.yield()
    XCTAssertEqual(findCount, 1)

    controls = nil
    XCTAssertNil(weakControls)
    try? await Task.sleep(for: .milliseconds(150))

    XCTAssertEqual(findCount, 1)
  }

  func testDeallocatingControlsRemovesItsChildPanel() throws {
    let video = transparentWindow()
    defer { video.close() }
    var controls: PictureInPictureControls? = PictureInPictureControls()
    weak let weakControls = controls
    controls?.attach(to: video, tabID: UUID(), video: nil)
    let panel = try XCTUnwrap(controls?.panel)
    XCTAssertTrue(video.childWindows?.contains(panel) == true)

    controls = nil

    XCTAssertNil(weakControls)
    XCTAssertFalse(video.childWindows?.contains(panel) == true)
    XCTAssertFalse(panel.isVisible)
  }

  /// macOS looks at the window when its behavior changes, so it must be non-activating by then.
  func testVideoWindowMayAppearOverAnotherAppsFullscreenWindow() throws {
    let video = ChromiumVideoWindow()
    defer { video.close() }
    let controls = PictureInPictureControls()
    controls.attach(to: video, tabID: UUID(), video: nil)
    defer { controls.detach() }

    let panel = try XCTUnwrap(controls.panel)
    for behavior in [video.collectionBehavior, panel.collectionBehavior] {
      XCTAssertTrue(behavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
      XCTAssertTrue(behavior.isDisjoint(with: [.fullScreenPrimary, .primary]))
    }
    XCTAssertEqual(video.independentAtBehaviorChange, true)
    XCTAssertTrue(video.canHide, "hiding Shaar still hides the video")
    XCTAssertEqual(video.timesOrderedFront, 0)
  }

  func testVideoWindowThatOpensBehindAFullscreenAppIsOrderedInAgain() {
    let video = ChromiumVideoWindow()
    defer { video.close() }
    video.openedOnAnotherSpace = true
    let controls = PictureInPictureControls()
    controls.attach(to: video, tabID: UUID(), video: nil)
    defer { controls.detach() }
    XCTAssertEqual(video.timesOrderedFront, 1)
  }

  func testReuseKeepsAllSpacesMembershipWhenAlreadyOnActiveSpace() throws {
    let video = ChromiumVideoWindow()
    defer { video.close() }
    let controls = PictureInPictureControls()
    defer { controls.detach() }
    let tab = UUID()
    controls.attach(to: video, tabID: tab, video: nil)
    controls.detach()
    video.behaviors.removeAll()
    controls.attach(to: video, tabID: tab, video: nil)
    XCTAssertTrue(
      video.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
    XCTAssertTrue(
      video.behaviors.allSatisfy { $0.contains(.canJoinAllSpaces) },
      "reusing a visible video window on the active Space must not strip CanJoinAllSpaces")
    XCTAssertEqual(video.timesOrderedFront, 0)
  }

  func testReusedVideoRejoinsFullscreenAfterItsPreviousSpaceDisappears() async throws {
    let video = ChromiumVideoWindow()
    defer { video.close() }
    let center = NotificationCenter()
    let controls = PictureInPictureControls(workspaceCenter: center)
    defer { controls.detach() }
    let tab = UUID()
    controls.attach(to: video, tabID: tab, video: nil)
    controls.detach()
    controls.attach(to: video, tabID: tab, video: nil)
    video.behaviors.removeAll()
    video.openedOnAnotherSpace = true
    video.onOrderFront = { video.openedOnAnotherSpace = false }
    center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    let placed = await eventually(within: .seconds(3)) {
      video.timesOrderedFront == 1
        && video.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary])
        && !video.collectionBehavior.contains(.moveToActiveSpace)
    }
    XCTAssertTrue(placed)
    XCTAssertTrue(video.behaviorsAtOrderFront.contains { $0.contains(.moveToActiveSpace) })
    XCTAssertEqual(video.independentAtBehaviorChange, true)
    video.openedOnAnotherSpace = true
    center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    controls.detach()
    try await Task.sleep(for: .milliseconds(500))
    XCTAssertEqual(video.timesOrderedFront, 1)
  }

  func testOffSpaceVideoUsesMoveToActiveSpaceAndRestoresAllSpacesAsynchronously() async throws {
    let video = ChromiumVideoWindow()
    defer { video.close() }
    video.openedOnAnotherSpace = true
    let controls = PictureInPictureControls()
    defer { controls.detach() }
    controls.attach(to: video, tabID: UUID(), video: nil)

    let panel = try XCTUnwrap(controls.panel)
    XCTAssertEqual(video.timesOrderedFront, 1)
    let atOrderFront = try XCTUnwrap(video.behaviorsAtOrderFront.first)
    XCTAssertTrue(
      atOrderFront.contains(.moveToActiveSpace),
      "off-Space orderFrontRegardless must set MoveToActiveSpace so WindowServer moves the window")
    XCTAssertTrue(atOrderFront.contains(.fullScreenAuxiliary))
    XCTAssertFalse(
      atOrderFront.contains(.canJoinAllSpaces),
      "MoveToActiveSpace is incompatible with CanJoinAllSpaces while ordering front")

    let restored = await eventually(within: .seconds(1)) {
      video.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary])
        && !video.collectionBehavior.contains(.moveToActiveSpace)
        && panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary])
        && !panel.collectionBehavior.contains(.moveToActiveSpace)
    }
    XCTAssertTrue(
      restored, "both video and controls panel must asynchronously restore CanJoinAllSpaces")
  }

  func testPlacementCheckRunsAllCheckpointsAndCatchesLateOffSpaceDrop() async throws {
    let video = ChromiumVideoWindow()
    defer { video.close() }
    let center = NotificationCenter()
    let controls = PictureInPictureControls(workspaceCenter: center)
    defer { controls.detach() }
    controls.attach(to: video, tabID: UUID(), video: nil)

    // Still on the active Space past the 150ms checkpoint, then drops off-Space when Chromium
    // re-shows the window later in the transition.
    center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    try await Task.sleep(for: .milliseconds(220))
    XCTAssertEqual(video.timesOrderedFront, 0)

    video.openedOnAnotherSpace = true
    video.onOrderFront = {
      if video.timesOrderedFront >= 2 { video.openedOnAnotherSpace = false }
    }

    let recovered = await eventually(within: .seconds(2)) {
      video.timesOrderedFront == 2 && !video.openedOnAnotherSpace
    }
    XCTAssertTrue(
      recovered, "later checkpoints must catch a window that drops off-Space after 150ms")
    try await Task.sleep(for: .milliseconds(500))
    XCTAssertEqual(video.timesOrderedFront, 2, "must not reorder once back on active Space")
  }

  func testOcclusionChangeWhileOffActiveSpaceTriggersPlacementRecovery() async throws {
    let video = ChromiumVideoWindow()
    defer { video.close() }
    let controls = PictureInPictureControls()
    defer { controls.detach() }
    controls.attach(to: video, tabID: UUID(), video: nil)
    try await Task.sleep(for: .milliseconds(1300))
    XCTAssertEqual(video.timesOrderedFront, 0)

    video.openedOnAnotherSpace = true
    video.onOrderFront = { video.openedOnAnotherSpace = false }
    NotificationCenter.default.post(
      name: NSWindow.didChangeOcclusionStateNotification, object: video)

    let recovered = await eventually(within: .seconds(1)) { video.timesOrderedFront == 1 }
    XCTAssertTrue(recovered, "occlusion state change while off-Space must schedule recovery")
  }

  func testWindowsOfOtherClassesKeepTheirBehavior() {
    let window = transparentWindow()
    defer { window.close() }
    window.collectionBehavior = [.canJoinAllSpaces, .managed]
    let controls = PictureInPictureControls()
    controls.attach(to: window, tabID: UUID(), video: nil)
    defer { controls.detach() }
    XCTAssertEqual(window.collectionBehavior, [.canJoinAllSpaces, .managed])
  }

  func testCaptureControlsOverVideo() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let cases: [(String, PictureInPictureControlsView.Presentation, Int)] = [
      ("pip-controls", .init(isPlaying: true, isLive: false), 200),
      ("pip-controls-paused", .init(isPlaying: false, isLive: false), 200),
      ("pip-controls-live", .init(isPlaying: true, isLive: true), 100),
      ("pip-controls-tucked", .init(isPlaying: true, isLive: false, isTucked: true), 5),
    ]
    for (name, presentation, minimum) in cases {
      let bitmap = try capture(presentation, to: root.appending(path: "\(name).png"))
      XCTAssertGreaterThan(whitePixels(in: bitmap), minimum, "\(name) shows no controls")
    }
  }

  private func transparentWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 1400, y: 120, width: 356, height: 200), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    return window
  }

  private func capture(
    _ presentation: PictureInPictureControlsView.Presentation, to url: URL
  ) throws -> NSBitmapImageRep {
    let size = NSSize(width: 356, height: 200)
    let container = NSView(frame: NSRect(origin: .zero, size: size))
    let video = NSImageView(frame: container.bounds)
    video.image = Self.videoFrame(size)
    video.imageScaling = .scaleAxesIndependently
    container.addSubview(video)
    let controls = PictureInPictureControlsView(frame: container.bounds)
    controls.presentation = presentation
    controls.setControlsShown(true, animated: false)
    container.addSubview(controls)
    let window = NSWindow(
      contentRect: container.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = container
    defer { window.close() }
    container.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(container.bitmapImageRepForCachingDisplay(in: container.bounds))
    container.cacheDisplay(in: container.bounds, to: bitmap)
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
    return bitmap
  }

  /// A stand-in video frame: a dusk gradient with a horizon.
  private static func videoFrame(_ size: NSSize) -> NSImage {
    NSImage(size: size, flipped: false) { rect in
      NSGradient(
        starting: NSColor(srgbRed: 0.95, green: 0.55, blue: 0.3, alpha: 1),
        ending: NSColor(srgbRed: 0.2, green: 0.25, blue: 0.5, alpha: 1))?
        .draw(in: rect, angle: 90)
      NSColor(srgbRed: 0.1, green: 0.14, blue: 0.2, alpha: 1).setFill()
      NSRect(x: 0, y: 0, width: rect.width, height: rect.height * 0.3).fill()
      return true
    }
  }

  private func whitePixels(in bitmap: NSBitmapImageRep) -> Int {
    var count = 0
    for x in 0..<bitmap.pixelsWide {
      for y in 0..<bitmap.pixelsHigh {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        if color.redComponent > 0.95 && color.greenComponent > 0.95 && color.blueComponent > 0.95 {
          count += 1
        }
      }
    }
    return count
  }
}

private final class CountingNotificationCenter: NotificationCenter, @unchecked Sendable {
  private(set) var removals = 0

  override func removeObserver(_ observer: Any) {
    removals += 1
    super.removeObserver(observer)
  }
}

/// A video that opened while Shaar was in fullscreen, low on a screen whose Dock comes back later.
@MainActor
private final class DockCase {
  let video: NSWindow
  let start = CGRect(x: 727, y: 13, width: 284, height: 160)
  let aboveDock = CGRect(x: 727, y: 72, width: 284, height: 160)
  private(set) var controls: PictureInPictureControls!
  let workspace = CountingNotificationCenter()
  private var visible = CGRect(x: 0, y: 0, width: 1024, height: 768)

  init(video: NSWindow, dockShown: Bool = false) {
    self.video = video
    video.setFrame(start, display: false)
    if dockShown { showDock() }
    controls = PictureInPictureControls(
      workspaceCenter: workspace, visibleFrameForWindow: { [unowned self] _ in visible })
    attach()
  }

  func attach() { controls.attach(to: video, tabID: UUID(), video: nil) }

  func showDock() { visible = CGRect(x: 0, y: 60, width: 1024, height: 678) }

  func announceSpace() {
    workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
  }

  func announceScreenArea() {
    NotificationCenter.default.post(
      name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
  }

  func end() {
    controls.detach()
    video.close()
  }
}

/// Behaves like Chromium's video window and is never on screen.
private final class ChromiumVideoWindow: NSWindow {
  var openedOnAnotherSpace = false
  private(set) var timesOrderedFront = 0
  private(set) var independentAtBehaviorChange: Bool?
  private var isIndependent = false

  init() {
    super.init(
      contentRect: NSRect(x: 1400, y: 120, width: 356, height: 200), styleMask: .borderless,
      backing: .buffered, defer: true)
    isReleasedWhenClosed = false
    alphaValue = 0
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .managed, .fullScreenPrimary]
  }

  @objc func setActivationIndependence(_ independence: Bool) {
    isIndependent = independence
    canHide = !independence
  }

  var behaviors: [NSWindow.CollectionBehavior] = []
  override var collectionBehavior: NSWindow.CollectionBehavior {
    didSet {
      independentAtBehaviorChange = isIndependent
      behaviors.append(collectionBehavior)
    }
  }

  private(set) var behaviorsAtOrderFront: [NSWindow.CollectionBehavior] = []
  var onOrderFront: (() -> Void)?

  override var isVisible: Bool { openedOnAnotherSpace }
  override var isOnActiveSpace: Bool { !openedOnAnotherSpace }
  override func orderFrontRegardless() {
    timesOrderedFront += 1
    behaviorsAtOrderFront.append(collectionBehavior)
    onOrderFront?()
  }
}
