// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import XCTest

@testable import ArcusisBrowser

@MainActor
final class PictureInPictureBarTests: XCTestCase {
  func testBackToTabNamesOnlyTheSiteAndClearsItOnDetach() throws {
    let controls = PictureInPictureControls()
    let button = try XCTUnwrap(controls.view.button(.backToTab))
    let base = try XCTUnwrap(button.toolTip)
    let url = try XCTUnwrap(URL(string: "https://example.com/path?query=private"))
    controls.view.setBackToTabSite(url)
    XCTAssertEqual(button.toolTip, "\(base), example.com")
    XCTAssertEqual(button.accessibilityLabel(), button.toolTip)
    controls.detach()
    XCTAssertEqual(button.toolTip, base)
    XCTAssertEqual(button.accessibilityLabel(), base)
  }

  func testClockRejectsInvalidSamplesAndStopsAtEnd() throws {
    var sample: [String: Any] = ["position": 3, "duration": 10, "rate": 2, "ageMs": 500]
    let clock = try XCTUnwrap(PictureInPictureClock(sample, now: 100))
    XCTAssertEqual(clock.position(at: 101), 6)
    XCTAssertEqual(clock.position(at: 120), 10)
    for key in sample.keys {
      for bad: Any in [true, -1, Double.infinity, Double.nan, "1"] {
        var invalid = sample
        invalid[key] = bad
        XCTAssertNil(PictureInPictureClock(invalid), key)
      }
    }
    sample["duration"] = 2
    XCTAssertNil(PictureInPictureClock(sample))
  }

  func testBarReflowsAndOnlyOffersRegisteredActions() throws {
    let view = PictureInPictureControlsView(frame: NSRect(x: 0, y: 0, width: 420, height: 236))
    XCTAssertFalse(view.availableControls.contains(.previous))
    XCTAssertTrue(view.timeline.isHidden)
    view.presentation.actions = [.previous, .next, .microphone, .camera, .hangUp]
    view.presentation.clock = PictureInPictureClock([
      "position": 2, "duration": 500, "rate": 1, "ageMs": 0,
    ])
    for width in [420, 284, 200, 160] {
      view.setFrameSize(NSSize(width: width, height: 160))
      view.layoutSubtreeIfNeeded()
      XCTAssertFalse(view.timeline.isHidden)
      XCTAssertTrue(
        view.availableControls.isSuperset(of: [.microphone, .hangUp, .camera, .playPause]))
      var frames = [view.timeline.frame]
      for control in view.availableControls {
        let button = try XCTUnwrap(view.button(control))
        XCTAssertNotNil(button.accessibilityLabel())
        XCTAssertNotNil(button.toolTip)
        XCTAssertTrue(view.bounds.contains(button.frame))
        XCTAssertFalse(frames.contains { $0.intersects(button.frame) })
        frames.append(button.frame)
      }
    }
    view.presentation.isLive = true
    view.presentation.actions = [.next]
    view.layoutSubtreeIfNeeded()
    XCTAssertTrue(view.timeline.isHidden)
    XCTAssertFalse(view.availableControls.contains(.skipBack))
    XCTAssertTrue(view.availableControls.contains(.next))
    XCTAssertFalse(view.availableControls.contains(.camera))
  }

  func testCommandsRequireCurrentOffersAndValidSeek() throws {
    let controls = PictureInPictureControls()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 240),
      styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    defer { window.close() }
    let tab = UUID()
    var video = PictureInPictureVideo(isPlaying: true, isLive: false)
    video.clock = PictureInPictureClock(["position": 2, "duration": 10, "ageMs": 0, "rate": 1])
    video.actions = [.previous, .next, .microphone, .camera, .hangUp]
    var commands: [PictureInPictureControls.Command] = []
    controls.onCommand = { owner, command in
      XCTAssertEqual(owner, tab)
      commands.append(command)
    }
    controls.attach(to: window, tabID: tab, video: video)
    defer { controls.detach() }
    XCTAssertTrue(commands.isEmpty)
    XCTAssertFalse(controls.view.timeline.isCounting)
    let entered = try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    controls.view.mouseEntered(with: entered)
    XCTAssertTrue(controls.view.timeline.isCounting)
    controls.view.mouseExited(with: entered)
    XCTAssertFalse(controls.view.timeline.isCounting)
    for control: PictureInPictureControlsView.Control in [
      .previous, .next, .microphone, .camera, .hangUp,
    ] {
      controls.view.button(control)?.performClick(nil)
    }
    let slider = controls.view.timeline.slider
    slider.doubleValue = 8
    XCTAssertFalse(slider.isContinuous)
    XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
    controls.view.onSeek?(.nan)
    controls.view.onSeek?(11)
    controls.update(nil)
    controls.view.onControl?(.hangUp)
    controls.view.onSeek?(1)
    XCTAssertEqual(
      commands,
      [
        .action(.previous), .action(.next), .action(.microphone),
        .action(.camera), .action(.hangUp), .seek(8),
      ])
  }

  func testDetachingAnOrderedPanelLeavesTheKeyWindowUnchanged() throws {
    let window = NSWindow(
      contentRect: NSRect(x: -2000, y: -2000, width: 420, height: 240),
      styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    defer { window.close() }
    let controls = PictureInPictureControls()
    controls.attach(to: window, tabID: UUID(), video: nil)
    defer { controls.detach() }
    let panel = try XCTUnwrap(controls.panel)
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertEqual(panel.alphaValue, 0)
    let key = NSApp.keyWindow
    panel.orderFront(nil)
    XCTAssertTrue(panel.isVisible)
    XCTAssertFalse(panel.isKeyWindow)
    let change = expectation(forNotification: NSWindow.didBecomeKeyNotification, object: nil)
    change.isInverted = true
    controls.detach()
    XCTAssertFalse(panel.isVisible)
    XCTAssertTrue(NSApp.keyWindow === key)
    wait(for: [change], timeout: 0.05)
  }

  func testInteractingWithVideoLeavesTextInputAlone() throws {
    let frame = CGRect(x: 0, y: 0, width: 420, height: 240)
    let editor = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
    let window = NSWindow(contentRect: frame, styleMask: [], backing: .buffered, defer: false)
    for item in [editor, window] {
      item.isReleasedWhenClosed = false
      item.alphaValue = 0
    }
    defer {
      window.close()
      editor.close()
    }
    let field = NSTextField(frame: frame)
    editor.contentView = field
    XCTAssertTrue(editor.makeFirstResponder(field))
    let responder = try XCTUnwrap(editor.firstResponder)
    let controls = PictureInPictureControls()
    var video = PictureInPictureVideo(isPlaying: true, isLive: false)
    video.clock = PictureInPictureClock(["position": 2, "duration": 10, "ageMs": 0, "rate": 0])
    var commands: [PictureInPictureControls.Command] = []
    controls.onCommand = { _, command in commands.append(command) }
    controls.attach(to: window, tabID: UUID(), video: video)
    defer { controls.detach() }
    let panel = try XCTUnwrap(controls.panel)
    controls.view.setControlsShown(true, animated: false)
    controls.view.layoutSubtreeIfNeeded()
    let pause = try XCTUnwrap(controls.view.button(.playPause))
    let slider = controls.view.timeline.slider
    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertFalse(controls.view.needsPanelToBecomeKey)
    func checkFocus() {
      XCTAssertTrue(editor.firstResponder === responder)
      XCTAssertFalse(panel.isKeyWindow)
    }
    XCTAssertTrue(pause.acceptsFirstMouse(for: nil))
    pause.performClick(nil)
    checkFocus()
    XCTAssertTrue(slider.acceptsFirstMouse(for: nil))
    slider.doubleValue = 5
    XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
    checkFocus()
    for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: CGPoint(x: 210, y: 120), modifierFlags: [], timestamp: 0,
          windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
      if type == .leftMouseDown {
        controls.view.mouseDown(with: event)
      } else {
        controls.view.mouseUp(with: event)
      }
    }
    checkFocus()
    XCTAssertEqual(commands, [.pause, .seek(5)])
    _ = pause.accessibilityPerformPress()
    _ = slider.accessibilityPerformIncrement()
    XCTAssertGreaterThan(slider.doubleValue, 5)
    _ = slider.accessibilityPerformDecrement()
    XCTAssertEqual(slider.doubleValue, 5, accuracy: 0.001)
    checkFocus()
    XCTAssertEqual(commands.count, 5)
    XCTAssertFalse(panel.isKeyWindow)
  }

  func testEnlargeStaysOnScreenAndRestores() {
    let frame = CGRect(x: -380, y: 45, width: 320, height: 180)
    let screen = CGRect(x: -1200, y: 40, width: 1200, height: 740)
    let window = NSWindow(contentRect: frame, styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    defer { window.close() }
    let controls = PictureInPictureControls(visibleFrameForWindow: { _ in screen })
    controls.attach(to: window, tabID: UUID(), video: nil)
    defer { controls.detach() }
    let original = window.frame
    controls.view.button(.enlarge)?.performClick(nil)
    XCTAssertTrue(screen.contains(window.frame))
    XCTAssertGreaterThan(window.frame.width, original.width)
    XCTAssertEqual(window.frame.width / window.frame.height, 16.0 / 9, accuracy: 0.01)
    controls.view.button(.enlarge)?.performClick(nil)
    XCTAssertEqual(window.frame, original)
    controls.view.button(.enlarge)?.performClick(nil)
    window.setFrameOrigin(CGPoint(x: -1050, y: 250))
    let moved = window.frame
    controls.view.button(.enlarge)?.performClick(nil)
    XCTAssertEqual(window.frame.size, original.size)
    XCTAssertEqual(window.frame.midX, moved.midX, accuracy: 1)
    XCTAssertEqual(window.frame.midY, moved.midY, accuracy: 1)
  }
}

@MainActor
final class PictureInPictureBarVisualTests: XCTestCase {
  func testVideoBar() throws {
    for scene in ["normal", "smallest", "live", "call", "compact"] {
      for backdrop in ["light", "dark", "photo"] {
        try render(scene, backdrop: backdrop)
      }
    }
  }

  private func render(_ scene: String, backdrop: String) throws {
    let widths = ["smallest": 284, "compact": 160]
    let width = CGFloat(widths[scene] ?? 420)
    let frame = NSRect(x: 0, y: 0, width: width, height: max(160, width * 9 / 16))
    let window = NSWindow(contentRect: frame, styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let video = NSView(frame: frame)
    video.wantsLayer = true
    video.layer?.backgroundColor = NSColor(white: backdrop == "light" ? 1 : 0.12, alpha: 1).cgColor
    if backdrop == "photo" {
      guard let file = ProcessInfo.processInfo.environment["SHAAR_PIP_BACKDROP"] else { return }
      let image = NSImageView(frame: frame)
      image.image = try XCTUnwrap(NSImage(contentsOfFile: file))
      image.imageScaling = .scaleProportionallyUpOrDown
      image.imageAlignment = .alignCenter
      image.frame.size.width = frame.height * 16 / 9
      image.frame.origin.x = frame.midX - image.frame.width / 2
      video.addSubview(image)
    }
    let view = PictureInPictureControlsView(frame: frame)
    let call = scene == "call"
    view.presentation.isLive = call || scene == "live"
    view.presentation.actions = call ? [.microphone, .camera, .hangUp] : [.previous, .next]
    view.presentation.microphoneOn = false
    view.presentation.cameraOn = false
    view.presentation.clock = PictureInPictureClock([
      "duration": 3672, "rate": 0, "ageMs": 0, "position": 1297,
    ])
    view.setControlsShown(true, animated: false)
    video.addSubview(view)
    window.contentView = video
    video.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    XCTAssertFalse(window.isVisible)
    let rtl = BrowserLanguage.currentLaunchLanguage.isRightToLeft
    let back = try XCTUnwrap(view.button(.backToTab))
    let close = try XCTUnwrap(view.button(.close))
    XCTAssertEqual(back.frame.midX > close.frame.midX, rtl)
    XCTAssertEqual(view.timeline.slider.userInterfaceLayoutDirection, .leftToRight)
    XCTAssertEqual(view.timeline.isHidden, view.presentation.isLive)
    if call {
      let camera = try XCTUnwrap(view.button(.camera))
      let hangUp = try XCTUnwrap(view.button(.hangUp))
      XCTAssertGreaterThan(hangUp.frame.minX - camera.frame.maxX, 12)
      XCTAssertTrue(camera.toolTip?.contains(rtl ? "כבויה" : "off") == true)
      XCTAssertTrue(
        view.button(.microphone)?.accessibilityLabel()?.contains(rtl ? "מושתק" : "muted") == true)
    }
    if backdrop == "light" {
      let bitmap = try VisualCapture.bitmap(of: video)
      for point in [CGPoint(x: close.frame.minX + 6, y: 14), CGPoint(x: 15, y: frame.height - 40)] {
        let color = try XCTUnwrap(
          bitmap.colorAt(x: Int(point.x), y: Int(point.y))?.usingColorSpace(.sRGB))
        XCTAssertLessThan(color.redComponent, 0.465)
      }
    }
    guard let path = ProcessInfo.processInfo.environment["SHAAR_PIP_PICTURES"] else { return }
    let name = "\(rtl ? "he" : "en")-\(scene)-\(backdrop).png"
    _ = try VisualCapture.render(video, to: URL(fileURLWithPath: path).appending(path: name))
  }
}
