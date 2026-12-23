// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing
import WebKit

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct WebKitHistoryTests {
  // MARK: Which documents are visits

  private static let first = URL(string: "https://player.example/one")!
  private static let second = URL(string: "https://player.example/two")!
  private static let morning = Date(timeIntervalSince1970: 1_700_000_000.25)

  @Test func aVisitKeepsItsTimeAndWaitsForItsTitle() throws {
    var log = WebKitVisitLog()
    #expect(log.arrived(at: Self.first, time: Self.morning) == nil)
    log.titleChanged("One")
    log.titleChanged("")
    #expect(log.settled(at: Self.first) == Self.morning)
    #expect(log.takeWaiting(from: .now) == nil)
    let saved = log.takeWaiting(from: Self.morning)
    let visit = try #require(saved)
    #expect(visit == WebKitVisit(address: Self.first, time: Self.morning, title: "One"))
    #expect(visit.historyRow["u"] as? String == Self.first.absoluteString)
    #expect(visit.historyRow["t"] as? String == "One")
    #expect(visit.historyRow["v"] as? [Double] == [1_700_000_000_250])
    #expect(log.takeWaiting() == nil)
  }

  @Test func theSameAddressIsOneVisit() {
    var log = WebKitVisitLog()
    _ = log.arrived(at: Self.first)
    #expect(log.arrived(at: Self.first) == nil)
    #expect(log.settled(at: Self.first) != nil)
    #expect(log.settled(at: Self.first) == nil)
    #expect(log.takeWaiting()?.address == Self.first)
    _ = log.arrived(at: Self.first)
    #expect(log.settled(at: Self.first) == nil)
    // The page moved inside itself, and then it was reloaded.
    #expect(log.settled(at: Self.second) == nil)
    _ = log.arrived(at: Self.second)
    #expect(log.settled(at: Self.second) == nil)
  }

  @Test func theNextDocumentReleasesAVisitThatStillWaits() {
    var log = WebKitVisitLog()
    _ = log.arrived(at: Self.first)
    #expect(log.arrived(at: Self.second)?.address == Self.first)
    #expect(log.takeWaiting()?.address == Self.second)
  }

  @Test func onlyWebAddressesAreVisits() throws {
    var log = WebKitVisitLog()
    _ = log.arrived(at: try #require(URL(string: "about:blank")))
    #expect(log.takeWaiting() == nil)
    _ = log.arrived(at: try #require(URL(string: "data:text/html,x")))
    #expect(log.takeWaiting() == nil)
  }

  // MARK: What reaches the profile's history

  @Test func aVisitShowsInHistoryAndInTheSuggestions() async throws {
    let fixture = try WebKitTabFixture()
    fixture.store.library.onLoad = { [runtime = fixture.runtime] key, _, completion in
      let rows = runtime.visits.map { $0.row.merging(["n": 1]) { old, _ in old } }
      completion(.success(key.section == .history ? rows : [[String: Any]]()))
    }
    fixture.store.library.refresh(fixture.profileID, section: .history)
    let before = Date.now
    try await fixture.open("<title>Harbour film</title>", at: "https://player.example/harbour")
    try await waitUntil("History has the visit") {
      fixture.store.library.history[fixture.profileID]?.isEmpty == false
    }
    let entry = try #require(fixture.store.library.history[fixture.profileID]?.first)
    #expect(entry.address == "https://player.example/harbour")
    #expect(entry.title == "Harbour film")
    #expect(entry.lastVisit.timeIntervalSince(before) > -0.01)
    #expect(entry.lastVisit <= .now)
    #expect(fixture.runtime.visits.map(\.profileID) == [fixture.profileID.uuidString])

    fixture.store.closeTab(fixture.tab.id)
    fixture.store.commandQuery = "harbour"
    #expect(
      fixture.store.commandSections.contains { section in
        section.results.contains { "\($0)".contains("https://player.example/harbour") }
      })
  }

  @Test func reloadsAndMovesInsideThePageAddNothing() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open(at: "https://player.example/one")
    try await fixture.show("<title>Again</title>", at: "https://player.example/one", in: page)
    _ = try await page.view.evaluateJavaScript("history.pushState({}, '', '/inside'); 0")
    try await waitUntil("The page moves") { page.address.path() == "/inside" && page.isSettled }
    try await fixture.show("<title>Inside</title>", at: "https://player.example/inside", in: page)
    try await fixture.expectVisits("/one")
    try await fixture.show("<title>Two</title>", at: "https://player.example/two", in: page)
    try await fixture.expectVisits("/one", "/two")
  }

  @Test func aTitleThatAScriptSetsAfterTheLoadCounts() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open("<title>Page</title>", at: "https://player.example/one")
    _ = try await page.view.evaluateJavaScript("document.title = 'Page one'; 0")
    try await fixture.expectVisits("/one")
    #expect(fixture.runtime.visits.first?.row["t"] as? String == "Page one")
  }

  @Test func aPageWithoutATitleIsAVisitToo() async throws {
    let fixture = try WebKitTabFixture()
    try await fixture.open("<p>No title</p>", at: "https://player.example/one")
    try await waitUntil("The visit is saved") { !fixture.runtime.visits.isEmpty }
    try await fixture.expectVisits("/one")
    #expect(fixture.runtime.visits.first?.row["t"] as? String == "")
  }

  @Test func aFailedLoadIsNoVisitAndGoingBackFromItAddsNothing() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open(at: "https://player.example/one")
    page.showFailedLoad(of: Self.second)
    page.goBack()
    #expect(page.address == Self.first)
    try await fixture.expectVisits("/one")
  }

  @Test func aTabThatClosesWhileItLoadsKeepsItsVisit() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open(at: "https://player.example/one")
    try await fixture.expectVisits("/one")
    _ = page.visits.arrived(at: Self.second)
    #expect(fixture.engine.webKitTabs.close(fixture.tab.id))
    try await fixture.expectVisits("/one", "/two")
  }

  // MARK: Within the second that a visit waits

  @Test func closingTheTabSavesItsVisitAtOnce() async throws {
    let fixture = try WebKitTabFixture()
    try await fixture.open(at: "https://player.example/one")
    fixture.store.closeTab(fixture.tab.id)
    #expect(fixture.runtime.visitedAddresses == ["https://player.example/one"])
    try await fixture.expectNoMoreVisits()
  }

  @Test func closingTheWindowSavesItsVisitsAtOnce() async throws {
    let fixture = try WebKitTabFixture()
    try await fixture.open(at: "https://player.example/one")
    fixture.engine.events.windowClosed(fixture.engine.windowID, quitting: false)
    #expect(fixture.runtime.visitedAddresses == ["https://player.example/one"])
    try await fixture.expectNoMoreVisits()
  }

  @Test func quittingSavesTheVisitsWhileTheEngineStillAnswers() async throws {
    let fixture = try WebKitTabFixture()
    try await fixture.open(at: "https://player.example/one")
    // The pages are still open: the engine closes the windows only after it was asked to quit.
    fixture.engine.events.quit()
    #expect(fixture.engine.webKitTabs.page(fixture.tab.id) != nil)
    #expect(fixture.runtime.visitedAddresses == ["https://player.example/one"])
    try await fixture.expectNoMoreVisits()
  }

  @Test func aVisitFromBeforeTheHistoryWasClearedStaysOut() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open(at: "https://player.example/one")
    fixture.engine.events.historyClearing(profileID: fixture.profileID)
    fixture.engine.webKitTabs.close(fixture.tab.id)
    try await fixture.expectNoMoreVisits()
    #expect(fixture.runtime.visitedAddresses.isEmpty)
    withExtendedLifetime(page) {}
  }

  @Test func clearingTheHistoryOfAnotherProfileKeepsTheVisit() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open(at: "https://player.example/one")
    fixture.engine.events.historyClearing(profileID: UUID())
    try await fixture.expectVisits("/one")
    fixture.engine.events.historyClearing(profileID: fixture.profileID)
    try await fixture.show("<title>Two</title>", at: "https://player.example/two", in: page)
    try await fixture.expectVisits("/one", "/two")
  }
}

extension WebKitTabFixture {
  /// Waits longer than a visit does.
  fileprivate func expectNoMoreVisits(
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let saved = runtime.visitedAddresses
    try await Task.sleep(for: .milliseconds(1_300))
    #expect(runtime.visitedAddresses == saved, sourceLocation: sourceLocation)
  }

  /// A visit is saved a second after its page has loaded.
  fileprivate func expectVisits(
    _ paths: String..., sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let expected = paths.map { "https://player.example" + $0 }
    try await waitUntil("The visits are saved", sourceLocation: sourceLocation) {
      runtime.visitedAddresses.count >= expected.count
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(runtime.visitedAddresses == expected, sourceLocation: sourceLocation)
  }
}
