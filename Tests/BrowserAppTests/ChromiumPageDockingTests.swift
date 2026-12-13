// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest

@testable import ArcusisBrowser

@MainActor
final class ChromiumPageDockingTests: XCTestCase {
  func testSelectingInspectedPageDocksOriginalFrontendInPageCard() {
    let tab = UUID()
    let other = UUID()
    checkDocking { card, page in
      card.select(NSView(), tabID: other, liveTabs: [tab, other])
      card.select(page, tabID: tab, liveTabs: [tab, other])
    }
  }

  func testAttachingInspectedPageDocksOriginalFrontendInPageCard() {
    checkDocking { card, page in
      card.attach(page)
    }
  }

  private func checkDocking(_ install: (ChromiumPageContainerView, NSView) -> Void) {
    let host = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
    let card = ChromiumPageContainerView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    let page = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 600))
    let frontend = NSView(frame: host.bounds)
    host.addSubview(frontend)
    host.addSubview(page)

    // PageViewHost synchronously docks beside the inspected page on frame changes,
    // falling back to the engine host if the page has no superview.
    page.postsFrameChangedNotifications = true
    let observer = NotificationCenter.default.addObserver(
      forName: NSView.frameDidChangeNotification, object: page, queue: nil
    ) { _ in
      MainActor.assumeIsolated {
        let parent = page.superview ?? host
        guard frontend.superview !== parent else { return }
        frontend.removeFromSuperview()
        parent.addSubview(frontend, positioned: .below, relativeTo: page)
        frontend.frame = parent.bounds
        page.frame = NSRect(
          x: 0, y: 0, width: parent.bounds.width * 0.6, height: parent.bounds.height)
      }
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    install(card, page)
    XCTAssertTrue(page.superview === card)
    XCTAssertTrue(frontend.superview === card)
    XCTAssertEqual(frontend.frame, card.bounds)
    XCTAssertEqual(page.frame.width, card.bounds.width * 0.6)
  }
}
