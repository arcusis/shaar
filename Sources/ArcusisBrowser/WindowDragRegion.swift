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
}

extension View {
  /// Moves the window at every part that has no control of its own. A window that is movable by its
  /// background should do that by itself, but on macOS 27.0 it does not once SwiftUI draws a background.
  func movesWindowAtEmptyParts() -> some View {
    contentShape(Rectangle()).gesture(WindowDragGesture())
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

/// Empty chrome that moves the window and answers double-clicks like the system titlebar.
final class WindowDragView: NSView {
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
