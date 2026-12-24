// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ShaarVerification

@Suite @MainActor
struct FullscreenWindowStateTests {
  @Test func aWindowMayOnlyMoveBackIntoTheUsableArea() throws {
    let area = try #require(NSScreen.main?.visibleFrame)
    let window = NSWindow(
      contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer { window.close() }

    // As after the Dock took one point at the lower edge.
    window.setFrame(
      NSRect(x: area.minX, y: area.minY - 1, width: area.width, height: area.height + 1),
      display: false)
    let below = FullscreenWindowState(window)
    #expect(below.move(of: window) == nil)
    let back = window.constrainFrameRect(window.frame, to: window.screen)
    #expect(back != window.frame)
    window.setFrame(back, display: false)
    #expect(below.move(of: window) == nil)
    window.setFrame(back.offsetBy(dx: 0, dy: 1), display: false)
    #expect(below.move(of: window) != nil)

    let middle = area.insetBy(dx: area.width / 4, dy: area.height / 4)
    window.setFrame(middle, display: false)
    let inside = FullscreenWindowState(window)
    #expect(inside.move(of: window) == nil)
    window.setFrame(middle.offsetBy(dx: 0, dy: 1), display: false)
    let fault = try #require(inside.move(of: window))
    #expect(fault.hasSuffix("usable area \(area) to \(area)"))
  }
}
