// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge

enum NativeWindowPlacement {
  enum Role {
    case browser
    case auxiliary
  }

  /// Shaar restores its own workspace and owns its tab strip. AppKit must not
  /// create another saved window or merge different profiles into a tab group.
  @MainActor static func configure(_ window: NSWindow, as role: Role) {
    window.tabbingMode = .disallowed
    window.isRestorable = false
    switch role {
    case .browser:
      window.collectionBehavior = [.primary, .fullScreenPrimary, .fullScreenAllowsTiling]
    case .auxiliary:
      window.collectionBehavior = [.auxiliary, .fullScreenAuxiliary, .moveToActiveSpace]
    }
  }

  /// A new window without an opener follows the display the user is working on.
  /// Popup coordinates still use the top of the primary display.
  @MainActor static func visibleFrames() -> [NSRect] {
    let screens = NSScreen.screens
    guard let main = NSScreen.main else { return screens.map(\.visibleFrame) }
    return [main.visibleFrame] + screens.filter { $0 !== main }.map(\.visibleFrame)
  }

  /// How far a new window sits right of and below the window it came from, as in Chromium.
  private static let cascade: CGFloat = 22

  static func frame(
    saved: WorkspaceWindowGeometry?, source: NSRect?, screens: [NSRect]
  ) -> NSRect {
    let first = usable(screens)[0]
    let proposed =
      saved.map { NSRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
      ?? source?.offsetBy(dx: cascade, dy: -cascade)
      ?? NSRect(x: first.midX - 600, y: first.midY - 390, width: 1200, height: 780)
    return fitted(proposed, minimum: NSSize(width: 760, height: 520), screens: screens)
  }

  /// Chromium's popup rules: the page gets the size it asked for, the window opens at the corner
  /// it named or beside its opener, and the whole window is then kept on one screen.
  static func popupFrame(
    _ bounds: ARCRequestedWindowBounds, chrome: NSSize, source: NSRect?, screens: [NSRect],
    primaryDisplayTop: CGFloat
  ) -> NSRect {
    let size = NSSize(
      width: bounds.contentSize.width + chrome.width,
      height: bounds.contentSize.height + chrome.height)
    let corner = popupCorner(
      bounds, neighbor: source ?? usable(screens)[0], primaryDisplayTop: primaryDisplayTop)
    return fitted(
      NSRect(origin: NSPoint(x: corner.x, y: corner.y - size.height), size: size),
      minimum: .zero, screens: screens)
  }

  /// The window's top-left corner in AppKit's bottom-left coordinates.
  private static func popupCorner(
    _ bounds: ARCRequestedWindowBounds, neighbor: NSRect, primaryDisplayTop: CGFloat
  ) -> NSPoint {
    if bounds.hasOrigin {
      return NSPoint(x: bounds.origin.x, y: primaryDisplayTop - bounds.origin.y)
    }
    return NSPoint(x: neighbor.minX + cascade, y: neighbor.maxY - cascade)
  }

  /// Never empty: without a display the result still needs a plausible screen.
  private static func usable(_ screens: [NSRect]) -> [NSRect] {
    let found = screens.filter { $0.width > 0 && $0.height > 0 && !$0.isInfinite && !$0.isNull }
    return found.isEmpty ? [NSRect(x: 0, y: 0, width: 1920, height: 1080)] : found
  }

  /// `proposed` on the screen it overlaps most, or the nearest one, no larger than that screen.
  private static func fitted(_ proposed: NSRect, minimum: NSSize, screens: [NSRect]) -> NSRect {
    let screen =
      usable(screens).max {
        let firstArea = intersectionArea(proposed, $0)
        let secondArea = intersectionArea(proposed, $1)
        if firstArea != secondArea { return firstArea < secondArea }
        return separationSquared(proposed, $0) > separationSquared(proposed, $1)
      } ?? proposed
    let width = min(max(proposed.width, minimum.width), screen.width)
    let height = min(max(proposed.height, minimum.height), screen.height)
    return NSRect(
      x: min(max(proposed.minX, screen.minX), max(screen.minX, screen.maxX - width)),
      y: min(max(proposed.minY, screen.minY), max(screen.minY, screen.maxY - height)),
      width: width, height: height)
  }

  private static func intersectionArea(_ first: NSRect, _ second: NSRect) -> CGFloat {
    let intersection = first.intersection(second)
    return intersection.isNull ? 0 : intersection.width * intersection.height
  }

  private static func separationSquared(_ first: NSRect, _ second: NSRect) -> CGFloat {
    let dx = max(0, max(second.minX - first.maxX, first.minX - second.maxX))
    let dy = max(0, max(second.minY - first.maxY, first.minY - second.maxY))
    return dx * dx + dy * dy
  }
}
