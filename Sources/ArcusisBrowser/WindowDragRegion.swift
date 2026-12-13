// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct WindowDragRegion: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView {
    WindowDragView()
  }

  func updateNSView(_ view: NSView, context: Context) {}

  static func titlebarDragFrame(
    contentBounds: NSRect, contentLayoutRect: NSRect, trafficLightsFrame: NSRect?,
    isFlipped: Bool = false, isRightToLeft: Bool = false,
    trailingAccessoryWidth: CGFloat = 0
  ) -> NSRect? {
    let top: CGFloat
    if isFlipped {
      top = contentLayoutRect.minY - contentBounds.minY
    } else {
      top = contentBounds.maxY - contentLayoutRect.maxY
    }
    guard top > 0 else { return nil }
    guard let trafficLightsFrame else { return nil }
    let originY = isFlipped ? contentBounds.minY : contentLayoutRect.maxY
    let startX: CGFloat
    let endX: CGFloat
    if isRightToLeft && trafficLightsFrame.midX > contentBounds.midX {
      startX = contentBounds.minX
      endX = min(
        trafficLightsFrame.minX - 8 - BrowserChromeLayout.titlebarAccessoryWidth,
        contentBounds.maxX - trailingAccessoryWidth)
    } else {
      let accessoryWidth = isRightToLeft ? 0 : BrowserChromeLayout.titlebarAccessoryWidth
      startX = max(
        contentBounds.minX,
        trafficLightsFrame.maxX + 8 + accessoryWidth)
      endX = contentBounds.maxX - (isRightToLeft ? trailingAccessoryWidth : 0)
    }
    guard startX < endX else { return nil }
    return NSRect(x: startX, y: originY, width: endX - startX, height: top)
  }

  static func makeTitlebarDragView(
    window: NSWindow, contentView: NSView, isRightToLeft: Bool = false,
    trailingAccessoryWidth: CGFloat = 0
  ) -> NSView {
    let view = WindowDragView()
    view.autoresizingMask = [.width, .minYMargin]
    updateTitlebarDragView(
      view, window: window, contentView: contentView, isRightToLeft: isRightToLeft,
      trailingAccessoryWidth: trailingAccessoryWidth)
    return view
  }

  static func updateTitlebarDragView(
    _ view: NSView, window: NSWindow, contentView: NSView, isRightToLeft: Bool = false,
    trailingAccessoryWidth: CGFloat = 0
  ) {
    let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
      .compactMap { window.standardWindowButton($0) }
    guard buttons.count == 3 else {
      if view.frame != .zero { view.frame = .zero }
      if !view.isHidden { view.isHidden = true }
      return
    }
    let trafficLights = buttons.compactMap { button -> NSRect? in
      guard let superview = button.superview else { return nil }
      return superview.convert(button.frame, to: contentView)
    }
    let trafficLightsFrame = trafficLights.reduce(nil as NSRect?) { current, frame in
      guard let current else { return frame }
      return current.union(frame)
    }
    let layoutRect = contentView.convert(window.contentLayoutRect, from: nil)
    if let frame = titlebarDragFrame(
      contentBounds: contentView.bounds, contentLayoutRect: layoutRect,
      trafficLightsFrame: trafficLightsFrame, isFlipped: contentView.isFlipped,
      isRightToLeft: isRightToLeft, trailingAccessoryWidth: trailingAccessoryWidth)
    {
      if view.frame != frame { view.frame = frame }
      if view.isHidden { view.isHidden = false }
    } else {
      if view.frame != .zero { view.frame = .zero }
      if !view.isHidden { view.isHidden = true }
    }
  }
}

/// What double-clicking a window's title bar does, as chosen in System Settings → Desktop & Dock.
enum TitlebarDoubleClickAction: Equatable {
  case zoom
  case minimize
  case doNothing

  static func current(in defaults: UserDefaults = .standard, isFullScreen: Bool = false) -> Self {
    resolve(
      action: defaults.string(forKey: "AppleActionOnDoubleClick"),
      legacyMinimize: defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"),
      isFullScreen: isFullScreen)
  }

  /// `legacyMinimize` is the Boolean that chose between minimize and zoom before the setting
  /// had more choices; it applies only when no action is set. The drag region stays live in
  /// native full screen, where the system title bar does nothing on double-click.
  static func resolve(action: String?, legacyMinimize: Bool, isFullScreen: Bool = false) -> Self {
    if isFullScreen { return .doNothing }
    switch action {
    case "Minimize": return .minimize
    case "None": return .doNothing
    case "Maximize", "Fill": return .zoom
    default: return legacyMinimize ? .minimize : .zoom
    }
  }

  /// Browser windows have no custom standard frame, so zoom fills the screen's visible area and
  /// a second double-click restores the previous frame.
  @MainActor func perform(on window: NSWindow) {
    switch self {
    case .zoom: window.zoom(nil)
    case .minimize: window.miniaturize(nil)
    case .doNothing: break
    }
  }
}

private final class WindowDragView: NSView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    guard let window else { return }
    if event.clickCount == 2 {
      TitlebarDoubleClickAction.current(isFullScreen: window.styleMask.contains(.fullScreen))
        .perform(on: window)
    } else {
      window.performDrag(with: event)
    }
  }
}
