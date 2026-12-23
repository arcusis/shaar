// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import SwiftUI
import Testing

@testable import ArcusisBrowser

@MainActor
struct LibraryEdgeScrollTests {
  static let right = NSPoint(x: 990, y: 300)
  static let left = NSPoint(x: 10, y: 300)
  static let middle = NSPoint(x: 500, y: 300)

  private func overview(
    _ edgeScroll: LibraryEdgeScroll, direction: LayoutDirection = .leftToRight
  ) async throws -> (OffscreenOverviewMount, SidebarTransfer, BrowserStore) {
    let profile = BrowserProfile(name: "Scale")
    let spaces = (0..<30).map {
      BrowserSpace(
        profileID: profile.id, name: "Space \($0)", symbol: "tray", tint: .ocean,
        tabs: [BrowserTab(url: URL(string: "https://example.test/\($0)")!)])
    }
    let store = BrowserStore(
      session: try BrowserSession(
        profiles: [profile], spaces: spaces, selectedSpaceID: spaces[0].id))
    let mounted = OffscreenOverviewMount(
      store: store, edgeScroll: edgeScroll, direction: direction)
    try await mounted.settle()
    let item = SidebarTransfer.tab(
      sessionID: store.dragSessionID, sourceSpaceID: spaces[0].id, tabID: spaces[0].tabs[0].id)
    return (mounted, item, store)
  }

  private func offset(_ edgeScroll: LibraryEdgeScroll) throws -> CGFloat {
    try #require(edgeScroll.content?.enclosingScrollView).contentView.bounds.minX
  }

  @Test func thirtySpacesTakeAboutFiveSecondsAndTheStartIsSlow() async throws {
    let edgeScroll = LibraryEdgeScroll()
    let (mounted, _, _) = try await overview(edgeScroll)
    defer { mounted.close() }
    let strip = try #require(edgeScroll.content?.enclosingScrollView)
    let end = try #require(strip.documentView).frame.width - strip.contentView.bounds.width
    #expect(end > 8_000)
    for (pointer, goal) in [(Self.right, end), (Self.left, 0)] {
      let start = try offset(edgeScroll)
      var seconds = 0.0
      var afterHalfASecond: CGFloat = 0
      while try offset(edgeScroll) != goal, seconds < 20 {
        edgeScroll.step(1.0 / 60, pointer: pointer)
        seconds += 1.0 / 60
        if seconds <= 0.5 { afterHalfASecond = abs(try offset(edgeScroll) - start) }
      }
      #expect((4.5...5.5).contains(seconds))
      #expect((40...140).contains(afterHalfASecond))
    }
  }

  /// The last Space stands before the card for a new one, 24 points apart and from the edge.
  @Test func tabReachesTheLastSpaceAfterScrolling() async throws {
    let edgeScroll = LibraryEdgeScroll()
    let (mounted, item, store) = try await overview(edgeScroll)
    defer { mounted.close() }
    let tab = store.session.spaces[0].tabs[0].id
    for _ in 0..<400 { edgeScroll.step(1.0 / 60, pointer: Self.right) }
    try await mounted.settle()
    #expect(try mounted.drop(item, at: 1_000 - 24 - 280 - 24 - 140))
    #expect(await eventually { store.session.spaces[29].tabs.last?.id == tab })
  }

  /// As in Hebrew: the strip starts at its right end, and the last Space is on the left.
  @Test func heldDragReachesTheLastSpaceFromRightToLeft() async throws {
    var isDown = true
    let edgeScroll = LibraryEdgeScroll(pointer: { _ in Self.left }, isButtonDown: { isDown })
    let (mounted, item, store) = try await overview(edgeScroll, direction: .rightToLeft)
    defer { mounted.close() }
    let tab = store.session.spaces[0].tabs[0].id
    #expect(try offset(edgeScroll) > 8_000)
    try mounted.hold(item, at: Self.left)
    // The way takes about 105 turns of the main actor, more than `eventually` waits for in any case.
    #expect(await eventually(within: .seconds(120)) { (try? offset(edgeScroll)) == 0 })
    isDown = false
    try await mounted.settle()
    #expect(try offset(edgeScroll) == 0)
    #expect(try mounted.drop(item, at: 24 + 280 + 24 + 140))
    #expect(await eventually { store.session.spaces[29].tabs.last?.id == tab })
  }

  @Test func leavingTheEdgeStopsAndStartsSlowAgain() async throws {
    let edgeScroll = LibraryEdgeScroll()
    let (mounted, _, _) = try await overview(edgeScroll)
    defer { mounted.close() }
    for _ in 0..<120 { edgeScroll.step(1.0 / 60, pointer: Self.right) }
    let reached = try offset(edgeScroll)
    edgeScroll.step(1.0 / 60, pointer: Self.middle)
    #expect(try offset(edgeScroll) == reached)
    edgeScroll.step(1.0 / 60, pointer: Self.right)
    #expect(try offset(edgeScroll) - reached < 1)
  }

  @Test func heldDragScrollsUntilTheButtonIsUp() async throws {
    var isDown = true
    let edgeScroll = LibraryEdgeScroll(pointer: { _ in Self.right }, isButtonDown: { isDown })
    let (mounted, item, _) = try await overview(edgeScroll)
    defer { mounted.close() }
    #expect(try offset(edgeScroll) == 0)
    try mounted.hold(item, at: Self.right)
    #expect(await eventually { (try? offset(edgeScroll)) ?? 0 > 20 })
    isDown = false
    try await Task.sleep(for: .milliseconds(200))
    let stopped = try offset(edgeScroll)
    try await Task.sleep(for: .milliseconds(200))
    #expect(try offset(edgeScroll) == stopped)
  }
}
