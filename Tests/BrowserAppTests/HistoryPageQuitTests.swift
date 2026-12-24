// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

/// A deletion waits as long as its note offers Undo. The engine takes it only before it quits.
@MainActor @Suite struct HistoryPageQuitTests {
  private let events = BrowserRuntimeEvents(runtime: ARCChromiumRuntime())

  /// Command-Q, the last window, and an update that starts the app again all ask this way.
  @Test func aQuitSendsTheDeletionsOfAllWindowsBeforeTheEngineEnds() throws {
    let windows = [
      try Window(events, page: "https://a.test/"), try Window(events, page: "https://b.test/"),
    ]
    events.runtime.onQuitRequested?()
    #expect(
      windows.map(\.source.deletions) == [[.page("https://a.test/")], [.page("https://b.test/")]])
  }

  @Test func afterACancelledQuitThePageStaysWithoutUndo() throws {
    let window = try Window(events, page: "https://a.test/")
    events.runtime.onQuitRequested?()
    events.runtime.onQuitCancelled?()
    #expect(window.store.showsHistoryPage && window.store.historyPage?.undoable == nil)

    events.runtime.onQuitRequested?()
    #expect(window.source.deletions.count == 1)
  }

  @Test func aWindowThatClosesSendsOnlyItsOwnDeletion() throws {
    let (closing, staying) = (
      try Window(events, page: "https://a.test/"), try Window(events, page: "https://b.test/")
    )
    #expect(events.router.windowClosed(closing.engine.windowID, quitting: false))
    #expect(closing.source.deletions == [.page("https://a.test/")])
    #expect(staying.source.deletions.isEmpty)
    #expect(staying.store.historyPage?.undoable == .page("https://b.test/"))
  }
}

/// A window whose history page has just deleted a page and still offers Undo.
@MainActor
private final class Window {
  let source = HistorySourceFixture()
  let store = BrowserStore(session: .fresh())
  let engine: BrowserEngine

  init(_ events: BrowserRuntimeEvents, page: String) throws {
    engine = try BrowserEngine(events: events, windowID: UUID().uuidString, store: store)
    source.visit(page, daysAgo: 0)
    store.historyCommands = HistoryCommands(
      makeSource: { [source] in source }, clear: {}, showSettings: {})
    store.showHistory()
    try #require(store.historyPage).delete(.page(page))
    #expect(source.deletions.isEmpty)
  }

  isolated deinit {
    engine.suspensionTask?.cancel()
    engine.memoryPressureSource?.cancel()
  }
}
