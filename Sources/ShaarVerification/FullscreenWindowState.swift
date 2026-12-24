// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// The browser window before a page goes to a window of its own. It has to stay as it was.
@MainActor
struct FullscreenWindowState {
  let entries: Int
  private let frame: NSRect
  private let usableArea: NSRect?

  init(_ window: NSWindow, _ browser: SimulatedFullscreenWindow) {
    self.init(window, entries: browser.entries)
  }

  init(_ window: NSWindow, entries: Int = 0) {
    self.entries = entries
    frame = window.frame
    usableArea = window.screen?.visibleFrame
  }

  func changes(to window: NSWindow, _ browser: SimulatedFullscreenWindow) -> [String] {
    [
      browser.entries == entries ? nil : "entries \(entries) to \(browser.entries)",
      browser.isFullscreen ? "fullscreen" : nil,
      move(of: window),
    ].compactMap(\.self)
  }

  /// The Dock can change the usable area of the screen at any time. macOS then moves a window that
  /// reaches out of it, and only to the place that it names here. Every other move is a fault.
  func move(of window: NSWindow) -> String? {
    let moved = window.constrainFrameRect(frame, to: window.screen)
    guard window.frame != frame, window.frame != moved else { return nil }
    return "frame \(frame) to \(window.frame), usable area \(Self.name(usableArea))"
      + " to \(Self.name(window.screen?.visibleFrame))"
  }

  private static func name(_ area: NSRect?) -> String { area.map { "\($0)" } ?? "none" }
}
