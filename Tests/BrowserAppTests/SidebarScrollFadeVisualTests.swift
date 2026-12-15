// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

@MainActor
final class SidebarScrollFadeVisualTests: XCTestCase {
  private enum Position: String, CaseIterable {
    case top, middle, bottom
  }

  nonisolated override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      SidebarVisualCaptureSupport.enabled,
      "Sidebar scroll captures require explicitly enabled GitHub Actions macOS CI")
  }

  override func setUp() async throws {
    try await super.setUp()
    // Always-visible scroll bars are the worst case for the tab list.
    UserDefaults.standard.set("Always", forKey: "AppleShowScrollBars")
  }

  override func tearDown() async throws {
    UserDefaults.standard.removeObject(forKey: "AppleShowScrollBars")
    try await super.tearDown()
  }

  func testCapturesLongTabListAtEachScrollPosition() async throws {
    let root = try SidebarVisualCaptureSupport.prepare()
    let store = try makeStore(tabCount: 60)
    for (name, appearance) in appearances {
      for position in Position.allCases {
        try await capture(
          store, named: "sidebar-scroll-long-\(position.rawValue)-\(name)", appearance: appearance,
          position: position, root: root)
      }
    }
  }

  func testCapturesShortTabListWithoutFades() async throws {
    let root = try SidebarVisualCaptureSupport.prepare()
    let store = try makeStore(tabCount: 4)
    for (name, appearance) in appearances {
      try await capture(
        store, named: "sidebar-scroll-short-\(name)", appearance: appearance, position: .top,
        root: root)
    }
  }

  private var appearances: [(String, NSAppearance.Name)] {
    [("light", .aqua), ("dark", .darkAqua)]
  }

  private func capture(
    _ store: BrowserStore, named name: String, appearance: NSAppearance.Name, position: Position,
    root: URL
  ) async throws {
    let mounted = try MountedChromeSidebar(
      view: BrowserSidebar(store: store),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 620), appearance: appearance)
    defer { mounted.close() }
    let scroller = try XCTUnwrap(mounted.scrollView)
    // Let the selected-tab reveal finish so it cannot undo the scroll below.
    try await Task.sleep(for: .milliseconds(400))
    // Lazy rows refine the content height as they appear, so scroll twice to land on the real end.
    for _ in 0..<3 {
      scroll(scroller, to: position)
      try await Task.sleep(for: .milliseconds(300))
    }
    _ = try await mounted.capture(
      to: root.appendingPathComponent("\(name).png"),
      requiredText: position == .top ? ["Tab 1"] : [])
  }

  private func scroll(_ scroller: NSScrollView, to position: Position) {
    let overflow = max(0, (scroller.documentView?.frame.height ?? 0) - scroller.contentSize.height)
    let offset: CGFloat =
      switch position {
      case .top: 0
      case .middle: overflow / 2
      case .bottom: overflow
      }
    scroller.contentView.scroll(to: NSPoint(x: 0, y: offset))
    scroller.reflectScrolledClipView(scroller.contentView)
  }

  private func makeStore(tabCount: Int) throws -> BrowserStore {
    let profileID = UUID()
    let tabs = (1...tabCount).map { index in
      BrowserTab(url: URL(string: "https://example\(index).com")!, title: "Tab \(index)")
    }
    let space = BrowserSpace(
      profileID: profileID, name: "Work", symbol: "briefcase", tint: .ocean, tabs: tabs,
      selectedTabID: tabs.first?.id)
    let session = try BrowserSession(
      profiles: [BrowserProfile(id: profileID, name: "Work")], spaces: [space],
      selectedSpaceID: space.id)
    return BrowserStore(session: session)
  }
}
