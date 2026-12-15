// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import XCTest

@testable import ArcusisBrowser

final class SidebarScrollEdgesTests: XCTestCase {
  private func edges(offset: CGFloat, content: CGFloat = 1000, viewport: CGFloat = 400)
    -> SidebarScrollEdges
  {
    SidebarScrollEdges(contentOffset: offset, contentHeight: content, viewportHeight: viewport)
  }

  func testListThatFitsHasNoFades() {
    XCTAssertEqual(edges(offset: 0, content: 300), SidebarScrollEdges())
    XCTAssertEqual(edges(offset: 0, content: 400), SidebarScrollEdges())
  }

  func testTopOfLongListFadesOnlyBelow() {
    let top = edges(offset: 0)
    XCTAssertFalse(top.hasContentAbove)
    XCTAssertTrue(top.hasContentBelow)
  }

  func testMiddleOfLongListFadesBothEdges() {
    let middle = edges(offset: 300)
    XCTAssertTrue(middle.hasContentAbove)
    XCTAssertTrue(middle.hasContentBelow)
  }

  func testBottomOfLongListFadesOnlyAbove() {
    let bottom = edges(offset: 600)
    XCTAssertTrue(bottom.hasContentAbove)
    XCTAssertFalse(bottom.hasContentBelow)
  }

  func testSubPointRemaindersDoNotFade() {
    XCTAssertFalse(edges(offset: 0.5).hasContentAbove)
    XCTAssertFalse(edges(offset: 599.5).hasContentBelow)
    XCTAssertTrue(edges(offset: 598).hasContentBelow)
  }

  func testRubberBandOverscrollKeepsTheFarEdgeClear() {
    XCTAssertEqual(edges(offset: -30), edges(offset: 0))
    let pastEnd = edges(offset: 640)
    XCTAssertTrue(pastEnd.hasContentAbove)
    XCTAssertFalse(pastEnd.hasContentBelow)
  }

  func testScrollGeometryAccountsForInsets() {
    let geometry = ScrollGeometry(
      contentOffset: CGPoint(x: 0, y: -10), contentSize: CGSize(width: 180, height: 1000),
      contentInsets: EdgeInsets(top: 10, leading: 0, bottom: 20, trailing: 0),
      containerSize: CGSize(width: 180, height: 420))
    let atTop = SidebarScrollEdges(geometry)
    XCTAssertFalse(atTop.hasContentAbove)
    XCTAssertTrue(atTop.hasContentBelow)
  }
}

@MainActor
final class SidebarScrollFadeTests: XCTestCase {
  private let size = NSSize(width: 160, height: 200)

  private func mount(rows: Int) -> (NSHostingView<AnyView>, NSWindow) {
    _ = NSApplication.shared
    let list = ScrollView {
      VStack(spacing: 0) {
        ForEach(0..<rows, id: \.self) { _ in Color.black.frame(height: 40) }
      }
    }
    .sidebarScrollFade(showsFade: true, reduceMotion: true)
    let host = NSHostingView(rootView: AnyView(list))
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    return (host, window)
  }

  private func settle(_ host: NSView, _ window: NSWindow) async throws {
    for _ in 0..<20 {
      window.displayIfNeeded()
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  /// Opacity of the pixel `y` points from the top of the hosted list (1 is solid).
  private func opacity(_ host: NSView, atY y: Int) throws -> CGFloat {
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsHigh) / host.bounds.height
    let color = try XCTUnwrap(
      bitmap.colorAt(x: Int(size.width / 2 * scale), y: Int(CGFloat(y) * scale)))
    return color.alphaComponent
  }

  func testScrollBarIsHiddenEvenWhenSystemAlwaysShowsScrollBars() async throws {
    UserDefaults.standard.set("Always", forKey: "AppleShowScrollBars")
    defer { UserDefaults.standard.removeObject(forKey: "AppleShowScrollBars") }
    let (host, window) = mount(rows: 30)
    defer { window.close() }
    try await settle(host, window)
    let scrollView = try XCTUnwrap(host.firstDescendant(of: NSScrollView.self))
    XCTAssertFalse(scrollView.hasVerticalScroller)
  }

  func testTopEdgeFadesOnlyWhenContentContinuesAbove() async throws {
    let (host, window) = mount(rows: 30)
    defer { window.close() }
    try await settle(host, window)
    XCTAssertGreaterThan(try opacity(host, atY: 1), 0.99, "top of list has nothing above")
    XCTAssertLessThan(try opacity(host, atY: Int(size.height) - 2), 0.2, "content below fades")

    let scrollView = try XCTUnwrap(host.firstDescendant(of: NSScrollView.self))
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: 400))
    scrollView.reflectScrolledClipView(scrollView.contentView)
    try await settle(host, window)
    XCTAssertLessThan(try opacity(host, atY: 1), 0.2, "content above fades")
  }

  func testListThatFitsHasNoFades() async throws {
    let (host, window) = mount(rows: 5)
    defer { window.close() }
    try await settle(host, window)
    XCTAssertGreaterThan(try opacity(host, atY: 1), 0.99)
    XCTAssertGreaterThan(try opacity(host, atY: Int(size.height) - 2), 0.99)
  }
}
