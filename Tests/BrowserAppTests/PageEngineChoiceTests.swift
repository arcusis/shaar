// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import SwiftUI
import Testing
import WebKit

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct PageEngineChoiceTests {
  private static let player = URL(string: "https://player.example/watch")!
  private static let ordinary = URL(string: "https://earlier.example/")!
  private static let netflix = URL(string: "https://www.netflix.com/watch/1")!

  private func fixture(
    at address: URL = ordinary, isPinned: Bool = false, choosesEngine: Bool = true
  ) async throws -> (WebKitTabFixture, ChromiumTabsRuntime) {
    let runtime = ChromiumTabsRuntime()
    let fixture = try WebKitTabFixture(
      BrowserTab(url: address, title: "First", isPinned: isPinned), choosesEngine: choosesEngine,
      runtime: runtime)
    fixture.engine.reconcile()
    try await waitUntil("The tab opens") { fixture.engine.shownTabs.contains(fixture.tab.id) }
    return (fixture, runtime)
  }

  private func waitForWebKit(
    _ fixture: WebKitTabFixture, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> WebKitPage {
    try await waitUntil("WebKit has the tab", sourceLocation: sourceLocation) {
      isInWebKit(fixture)
    }
    return try #require(fixture.engine.webKitTabs.page(fixture.tab.id))
  }

  private func isInWebKit(_ fixture: WebKitTabFixture) -> Bool {
    fixture.engine.webKitTabs.page(fixture.tab.id) != nil
  }

  private func address(_ fixture: WebKitTabFixture) -> URL? {
    fixture.store.session.page(forTabID: fixture.tab.id)?.tab.url
  }

  // MARK: Addresses that Shaar opens

  @Test func aSavedTabOpensInTheEngineOfItsSite() async throws {
    let (fixture, runtime) = try await fixture(at: Self.player)
    #expect(isInWebKit(fixture))
    #expect(runtime.opened.isEmpty)
    fixture.store.perform(.tab(space: fixture.store.session.selectedSpaceID, tab: fixture.other.id))
    try await waitUntil("The other tab opens") { !runtime.opened.isEmpty }
    #expect(runtime.opened == [fixture.other.id.uuidString])
  }

  @Test func theListCountsOnlyWhileTheSwitchIsOn() async throws {
    let (fixture, _) = try await fixture()
    let profileID = fixture.profileID
    #expect(fixture.engine.pageEngine(for: Self.netflix, profileID: profileID) == .webKit)
    fixture.store.preferences.setOpensListedSitesInWebKit(false)
    #expect(fixture.engine.pageEngine(for: Self.netflix, profileID: profileID) == .chromium)
    #expect(fixture.engine.pageEngine(for: Self.player, profileID: profileID) == .webKit)
  }

  /// Sign-in windows and small link windows never choose.
  @Test func aWindowThatDoesNotChooseKeepsChromium() async throws {
    let (fixture, runtime) = try await fixture(at: Self.player, choosesEngine: false)
    #expect(runtime.opened == [fixture.tab.id.uuidString])
    #expect(fixture.engine.pageEngine(for: Self.netflix, profileID: fixture.profileID) == .chromium)
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    #expect(runtime.navigated == [Self.player.absoluteString])
  }

  @Test func aTypedAddressChangesTheEngineAndKeepsTheTab() async throws {
    let (fixture, runtime) = try await fixture(isPinned: true)
    let before = try #require(fixture.store.session.page(forTabID: fixture.tab.id)?.tab)
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    let page = try await waitForWebKit(fixture)
    #expect(page.address == Self.player)
    #expect(runtime.navigated.isEmpty)
    #expect(!fixture.engine.liveTabs.contains(fixture.tab.id))
    var after = try #require(fixture.store.session.page(forTabID: fixture.tab.id)?.tab)
    #expect(after.url == Self.player)
    #expect(
      fixture.store.session.selectedSpace.tabs.map(\.id) == [fixture.tab.id, fixture.other.id])
    #expect(fixture.store.session.selectedPage?.tab.id == fixture.tab.id)
    #expect(fixture.store.session.closedTabs.isEmpty)
    #expect(fixture.store.rendererFailures.isEmpty)
    after.url = before.url
    after.title = before.title
    #expect(after == before)

    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    #expect(!isInWebKit(fixture))
    #expect(address(fixture) == Self.ordinary)
    #expect(runtime.opened.last == fixture.tab.id.uuidString)
    #expect(
      fixture.store.session.selectedSpace.tabs.map(\.id) == [fixture.tab.id, fixture.other.id])
  }

  /// SwiftUI updates the page's view only when something that it reads has changed.
  @Test func theViewOnScreenFollowsTheEngine() async throws {
    let (fixture, runtime) = try await fixture()
    let id = fixture.tab.id
    let host = NSHostingView(rootView: InspectorPage(engine: fixture.engine, tabID: id))
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless,
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    func shows(_ view: NSView?) -> Bool {
      guard let view, let container = Self.pageContainer(in: host) else { return false }
      return container.pageView === view && view.superview === container && !view.isHidden
    }
    try await waitUntil("The Chromium page shows") { shows(runtime.views[id.uuidString]) }
    let chromium = try #require(runtime.views[id.uuidString])
    let container = try #require(chromium.superview as? ChromiumPageContainerView)

    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    let page = try await waitForWebKit(fixture)
    try await waitUntil("The WebKit page shows") { shows(page.view) }
    #expect(page.view.superview === container)
    #expect(chromium.superview == nil)

    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    try await waitUntil("The new Chromium page shows") { shows(runtime.views[id.uuidString]) }
    #expect(runtime.views[id.uuidString]?.superview === container)
    #expect(page.view.superview == nil)
    #expect(!window.isVisible && !window.isKeyWindow && !window.isMainWindow)
  }

  private static func pageContainer(in view: NSView) -> ChromiumPageContainerView? {
    view as? ChromiumPageContainerView
      ?? view.subviews.lazy.compactMap { pageContainer(in: $0) }.first
  }

  @Test func aSplitKeepsBothTabsWhenOneChangesItsEngine() async throws {
    let (fixture, _) = try await fixture()
    fixture.store.splitTabs(fixture.tab.id, fixture.other.id)
    let split = try #require(fixture.store.selectedSplit)
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    _ = try await waitForWebKit(fixture)
    #expect(fixture.store.selectedSplit == split)
    #expect(fixture.engine.shownTabs == [fixture.tab.id, fixture.other.id])
  }

  @Test func aPageThatAsksWhetherToLeaveMayStay() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.asksBeforeClosing = true
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    let dialog = runtime.askToLeave(fixture)
    fixture.store.resolveJavaScriptDialog(dialog, accepted: false, input: nil)
    #expect(!isInWebKit(fixture))
    #expect(address(fixture) == Self.ordinary)
    #expect(fixture.engine.liveTabs.contains(fixture.tab.id))

    // The refused move is forgotten: the page goes on in place, and closing the tab closes it.
    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    #expect(runtime.navigated == [Self.ordinary.absoluteString])
    #expect(runtime.closed.count == 1)
    runtime.asksBeforeClosing = false
    fixture.store.closeTab(fixture.tab.id)
    #expect(fixture.store.session.page(forTabID: fixture.tab.id) == nil)
  }

  @Test func aNewerAddressWinsWhileThePageCloses() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.asksBeforeClosing = true
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    #expect(runtime.navigated.isEmpty)
    runtime.close(fixture.tab.id)
    try await waitUntil("The tab opens again") { runtime.opened.count == 2 }
    #expect(!isInWebKit(fixture))
    #expect(fixture.store.session.page(forTabID: fixture.tab.id) != nil)
  }

  @Test func aTabFromAnotherWindowOpensInTheEngineOfItsSite() async throws {
    let runtime = ChromiumTabsRuntime()
    let fixture = try WebKitTabFixture(BrowserTab(url: Self.player), runtime: runtime)
    runtime.owners[fixture.tab.id.uuidString] = "another window"
    fixture.engine.reconcile()
    try await Task.sleep(for: .milliseconds(120))
    #expect(!isInWebKit(fixture))
    runtime.owners[fixture.tab.id.uuidString] = nil
    _ = try await waitForWebKit(fixture)
    #expect(runtime.opened.isEmpty)
  }

  /// Another change of this window can come just after the other window let go of the tab.
  @Test func aTabFromAnotherWindowOpensOnlyOnce() async throws {
    let runtime = ChromiumTabsRuntime()
    let fixture = try WebKitTabFixture(BrowserTab(url: Self.player), runtime: runtime)
    let id = fixture.tab.id
    runtime.owners[id.uuidString] = "another window"
    fixture.engine.reconcile()
    try await Task.sleep(for: .milliseconds(120))
    runtime.owners[id.uuidString] = nil
    fixture.engine.reconcile()
    #expect(isInWebKit(fixture))
    try await waitUntil("The window stops waiting for the tab") {
      !fixture.engine.tabsAwaitingWindowTransfer.contains(id)
    }
    fixture.engine.reconcile()
    #expect(isInWebKit(fixture))
    #expect(!runtime.opened.contains(id.uuidString))
    #expect(!fixture.engine.liveTabs.contains(id))
  }

  /// Chromium takes the question away after two minutes and keeps the page.
  @Test func aQuestionThatRunsOutEndsTheMove() async throws {
    let (fixture, runtime) = try await fixture()
    let id = fixture.tab.id
    runtime.asksBeforeClosing = true
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    runtime.onJavaScriptDialogDismissed?(runtime.askToLeave(fixture))
    #expect(fixture.store.sheet == nil)
    try await waitUntil("The move ends") { fixture.engine.tabEngines[id]?.move == nil }
    #expect(!fixture.engine.tabsRestartingRenderer.contains(id))
    #expect(address(fixture) == Self.ordinary)
    // The page closes itself later, and its tab goes with it.
    runtime.close(id)
    #expect(fixture.store.session.page(forTabID: id) == nil)
  }

  /// The developer tools can answer the question. That also only takes it away.
  @Test func leavingInAnotherWayStillMovesTheTab() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.asksBeforeClosing = true
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    runtime.onJavaScriptDialogDismissed?(runtime.askToLeave(fixture))
    runtime.close(fixture.tab.id)
    _ = try await waitForWebKit(fixture)
    #expect(address(fixture) == Self.player)
  }

  // MARK: Back

  @Test func backReturnsAcrossTheChangeOnce() async throws {
    let (fixture, runtime) = try await fixture()
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    _ = try await waitForWebKit(fixture)
    let id = fixture.tab.id
    try await waitUntil("Back is offered") { fixture.engine.pages[id]?.canGoBack == true }
    fixture.engine.goBack(id)
    #expect(!isInWebKit(fixture))
    #expect(address(fixture) == Self.ordinary)
    runtime.report(id, Self.ordinary, back: false)
    #expect(fixture.engine.pages[id]?.canGoBack == false)
  }

  @Test func backUsesThePagesOwnHistoryFirst() async throws {
    let (fixture, runtime) = try await fixture(at: Self.player)
    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    let id = fixture.tab.id
    runtime.report(id, Self.ordinary, back: true)
    fixture.engine.goBack(id)
    #expect(runtime.wentBack == 1)
    #expect(!isInWebKit(fixture))
    runtime.report(id, Self.ordinary, back: false)
    #expect(fixture.engine.pages[id]?.canGoBack == true)
    fixture.engine.goBack(id)
    #expect(try await waitForWebKit(fixture).address == Self.player)
    try await waitUntil("Nothing is left to go back to") {
      fixture.engine.pages[id]?.canGoBack == false
    }
  }

  // MARK: Plain http

  private static let plain = URL(string: "http://player.example/plain")!

  @Test func aPlainAddressOpensInChromiumWhileSecureOnesAreRequired() async throws {
    let (saved, savedRuntime) = try await fixture(at: Self.plain)
    #expect(!isInWebKit(saved))
    #expect(savedRuntime.opened == [saved.tab.id.uuidString])

    let (fixture, runtime) = try await fixture()
    #expect(fixture.engine.navigateCurrentPage(to: Self.plain))
    #expect(runtime.navigated == [Self.plain.absoluteString])
    #expect(runtime.closed.isEmpty)
    #expect(fixture.engine.engineNotices.isEmpty)

    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    #expect(fixture.engine.navigateCurrentPage(to: Self.plain))
    #expect(try await waitForWebKit(fixture).address == Self.plain)
  }

  @Test func aPlainAddressThatChromiumMakesSecureStillReachesWebKit() async throws {
    let (fixture, runtime) = try await fixture()
    #expect(fixture.engine.navigateCurrentPage(to: Self.plain))
    runtime.report(fixture.tab.id, Self.player, commits: true)
    #expect(try await waitForWebKit(fixture).address == Self.player)
  }

  /// Without this the tab would end on an empty page without an address.
  @Test func aPlainLinkInWebKitMovesTheTabToChromium() async throws {
    let (fixture, runtime) = try await fixture(at: Self.player)
    let id = fixture.tab.id
    let page = try await waitForWebKit(fixture)
    try await fixture.show("<title>Player</title>", at: Self.player.absoluteString, in: page)
    _ = try await page.view.evaluateJavaScript("location.href = '\(Self.plain)'; 0")
    try await waitUntil("Chromium has the tab") { !isInWebKit(fixture) }
    #expect(address(fixture) == Self.plain)
    #expect(runtime.opened == [id.uuidString])
    #expect(fixture.store.rendererFailures.isEmpty)
    #expect(
      fixture.store.session.selectedSpace.tabs.map(\.id) == [fixture.tab.id, fixture.other.id])

    // Chromium found the page under https. The tab stays, or it could go back and forth for ever.
    runtime.report(id, Self.player, commits: true)
    try await Task.sleep(for: .milliseconds(50))
    #expect(runtime.questions.isEmpty)
    #expect(fixture.engine.pages[id]?.canGoBack == true)
    fixture.engine.goBack(id)
    #expect(try await waitForWebKit(fixture).address == Self.player)
  }

  @Test func aTypedAddressEndsTheStayInChromium() async throws {
    let (fixture, runtime) = try await fixture(at: Self.player)
    let page = try await waitForWebKit(fixture)
    #expect(fixture.engine.takePlainLoad(of: Self.plain, from: page))
    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    runtime.report(fixture.tab.id, Self.ordinary, commits: true)
    runtime.report(fixture.tab.id, Self.player, commits: true)
    #expect(try await waitForWebKit(fixture).address == Self.player)
  }

  /// The setting changes while the first page still loads, because the test server has no
  /// certificate for a secure one.
  @Test func aRedirectToAPlainAddressMovesTheTabToChromium() async throws {
    let server = try LoopbackFileServer()
    let folder = try await server.url().deletingLastPathComponent()
    let (fixture, runtime) = try await fixture()
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    #expect(fixture.engine.navigateCurrentPage(to: folder.appending(path: "moved")))
    try await waitUntil("The server has the request") { server.wasAskedToMove }
    #expect(isInWebKit(fixture))
    fixture.store.preferences.setHttpsOnlyMode(true, for: fixture.profileID)
    server.redirect()
    try await waitUntil("Chromium has the tab") { !isInWebKit(fixture) }
    #expect(address(fixture) == folder.appending(path: "page"))
    #expect(runtime.opened.last == fixture.tab.id.uuidString)
    runtime.report(fixture.tab.id, folder.appending(path: "page"), commits: true)
    #expect(fixture.engine.pages[fixture.tab.id]?.canGoBack == true)
    fixture.engine.goBack(fixture.tab.id)
    #expect(runtime.navigated == [Self.ordinary.absoluteString])
  }

  @Test func aPlainPopupOfAWebKitPageOpensInChromium() async throws {
    let (fixture, runtime) = try await fixture(at: Self.player)
    let page = try await waitForWebKit(fixture)
    try await fixture.show("<title>Player</title>", at: Self.player.absoluteString, in: page)
    _ = try await page.view.evaluateJavaScript("window.open('\(Self.plain)'); 0")
    try await waitUntil("Chromium has the popup") { runtime.opened.count == 1 }
    let popup = try #require(fixture.store.session.selectedPage?.tab)
    #expect(popup.id != fixture.tab.id)
    #expect(popup.url == Self.plain)
    #expect(fixture.engine.webKitTabs.ids == [fixture.tab.id])
  }

  @Test func aPlainLinkStaysInWebKitWhenTheUserAllowsIt() async throws {
    let server = try LoopbackFileServer()
    let first = try await server.url().deletingLastPathComponent().appending(path: "page")
    let (fixture, _) = try await fixture()
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    #expect(fixture.engine.navigateCurrentPage(to: first))
    let page = try await waitForWebKit(fixture)
    try await waitUntil("The page shows") { page.addressOnScreen == first }
    let second = first.appending(queryItems: [.init(name: "part", value: "2")])
    _ = try await page.view.evaluateJavaScript("location.href = '\(second)'; 0")
    try await waitUntil("The next page shows") { page.addressOnScreen == second }
    #expect(fixture.engine.webKitTabs.page(fixture.tab.id) === page)
  }

  // MARK: Links

  @Test func aLinkToAPlayerMovesTheTabAndBackReturns() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.report(fixture.tab.id, Self.ordinary, commits: true)
    runtime.report(fixture.tab.id, Self.player, back: true, commits: true)
    let page = try await waitForWebKit(fixture)
    #expect(page.address == Self.player)
    #expect(runtime.questions == [PageArrival.question(for: Self.player)])
    fixture.engine.goBack(fixture.tab.id)
    #expect(address(fixture) == Self.ordinary)
    #expect(!isInWebKit(fixture))
  }

  /// "false" is a popup, a reload, a history step, an error page or a certificate warning.
  @Test(arguments: ["false", nil])
  func aPageThatCannotTellHowItCameStaysInChromium(_ answer: String?) async throws {
    let (fixture, runtime) = try await fixture()
    runtime.answer = answer
    runtime.report(fixture.tab.id, Self.player, commits: true)
    try await waitUntil("The page is asked") { runtime.questions.count == 1 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(!isInWebKit(fixture))
    #expect(runtime.closed.isEmpty)
  }

  @Test func aLateAnswerDoesNotMoveTheTab() async throws {
    let (fixture, runtime) = try await fixture()
    fixture.engine.longestArrivalWait = .milliseconds(20)
    runtime.answerDelay = .milliseconds(50)
    runtime.report(fixture.tab.id, Self.player, commits: true)
    try await Task.sleep(for: .milliseconds(150))
    #expect(runtime.questions.count == 1)
    #expect(runtime.closed.isEmpty)
  }

  @Test func aPageThatMovedOnMeanwhileStaysInChromium() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.answerDelay = .milliseconds(50)
    runtime.report(fixture.tab.id, Self.player, commits: true)
    runtime.report(fixture.tab.id, Self.ordinary, commits: true)
    try await Task.sleep(for: .milliseconds(150))
    #expect(runtime.closed.isEmpty)
  }

  @Test func aChoiceMadeMeanwhileCounts() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.answerDelay = .milliseconds(50)
    runtime.report(fixture.tab.id, Self.player, commits: true)
    fixture.store.preferences.choosePageEngine(
      .chromium, for: Self.player, profileID: fixture.profileID)
    try await Task.sleep(for: .milliseconds(150))
    #expect(runtime.closed.isEmpty)
  }

  @Test func aRefusedMoveIsNotTriedAgain() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.asksBeforeClosing = true
    runtime.report(fixture.tab.id, Self.player, commits: true)
    try await waitUntil("The tab is asked to close") { runtime.closed.count == 1 }
    let dialog = runtime.askToLeave(fixture)
    fixture.store.resolveJavaScriptDialog(dialog, accepted: false, input: nil)
    runtime.report(fixture.tab.id, URL(string: "https://localhost/")!, commits: true)
    try await Task.sleep(for: .milliseconds(50))
    #expect(runtime.closed.count == 1)
  }

  @Test func aMoveInsideThePageAsksNothing() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.report(fixture.tab.id, Self.ordinary, commits: true)
    runtime.report(fixture.tab.id, Self.player, commits: true, sameDocument: true)
    try await Task.sleep(for: .milliseconds(50))
    #expect(runtime.questions.isEmpty)
  }

  // MARK: Offer

  private static let signIn = URL(string: "https://accounts.player.example/")!

  private func offer(_ fixture: WebKitTabFixture, tab: UUID? = nil) -> PageEngineNotice? {
    let notice = fixture.engine.engineNotices[tab ?? fixture.tab.id]
    return notice?.kind == .offersWebKit ? notice : nil
  }

  /// Signed in or not: Shaar cannot tell, so the tab moves only when the user says so.
  @Test func aPlayerReachedFromItsCompanysSiteIsOffered() async throws {
    let (fixture, runtime) = try await fixture()
    let id = fixture.tab.id
    runtime.report(id, Self.signIn, commits: true)
    #expect(offer(fixture) == nil)
    runtime.report(id, Self.player, commits: true)
    #expect(offer(fixture)?.address == Self.player)
    #expect(runtime.closed.isEmpty)

    // The page went on to another title without a new document.
    let title = Self.player.appending(path: "2")
    runtime.report(id, title, commits: true, sameDocument: true)
    fixture.engine.performEngineNotice(for: id)
    #expect(try await waitForWebKit(fixture).address == title)
    #expect(offer(fixture) == nil)
    fixture.engine.goBack(id)
    #expect(address(fixture) == Self.signIn)
  }

  @Test(arguments: ["false", nil])
  func aPlayerThatMayNotMoveByItselfIsOffered(_ answer: String?) async throws {
    let (fixture, runtime) = try await fixture()
    runtime.answer = answer
    runtime.report(fixture.tab.id, Self.player, commits: true)
    try await waitUntil("The page is offered") { offer(fixture) != nil }
    #expect(runtime.closed.isEmpty)
    runtime.report(fixture.tab.id, Self.ordinary, commits: true)
    #expect(offer(fixture) == nil)
  }

  @Test func aDismissedOfferStaysAwayInItsTab() async throws {
    let (fixture, runtime) = try await fixture()
    let id = fixture.tab.id
    runtime.report(id, Self.signIn, commits: true)
    runtime.report(id, Self.player, commits: true)
    fixture.engine.engineNoticeAppeared(for: id)
    runtime.report(id, Self.player.appending(path: "2"), commits: true)
    #expect(offer(fixture)?.isAnnounced == true)
    fixture.engine.dismissEngineNotice(for: id)
    runtime.report(id, Self.player, commits: true)
    #expect(fixture.engine.engineNotices.isEmpty)
    #expect(
      fixture.engine.pageEngine(for: Self.player, profileID: fixture.profileID) == .webKit)
  }

  @Test func theUserMayStayOnAPageAfterAcceptingTheOffer() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.asksBeforeClosing = true
    runtime.report(fixture.tab.id, Self.signIn, commits: true)
    runtime.report(fixture.tab.id, Self.player, commits: true)
    fixture.engine.performEngineNotice(for: fixture.tab.id)
    let dialog = runtime.askToLeave(fixture)
    fixture.store.resolveJavaScriptDialog(dialog, accepted: false, input: nil)
    #expect(!isInWebKit(fixture))
    #expect(address(fixture) == Self.player)
  }

  @Test func aSiteThatTheUserKeepsInChromiumIsNotOffered() async throws {
    let (fixture, runtime) = try await fixture()
    fixture.store.preferences.choosePageEngine(
      .chromium, for: Self.player, profileID: fixture.profileID)
    runtime.report(fixture.tab.id, Self.signIn, commits: true)
    runtime.report(fixture.tab.id, Self.player, commits: true)
    #expect(fixture.engine.engineNotices.isEmpty)
  }

  @Test func aClosedTabTakesItsOfferAlong() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.report(fixture.tab.id, Self.signIn, commits: true)
    runtime.report(fixture.tab.id, Self.player, commits: true)
    #expect(offer(fixture) != nil)
    fixture.store.closeTab(fixture.tab.id)
    #expect(fixture.engine.engineNotices.isEmpty)
  }

  @Test func aNewTabRemembersWhatItsOpenerShowed() async throws {
    let (fixture, runtime) = try await fixture()
    let signIn = URL(string: "https://accounts.player.example/")!
    runtime.report(fixture.tab.id, signIn, commits: true)
    let popup = UUID()
    runtime.openTab(popup, at: Self.player, from: fixture)
    runtime.report(popup, Self.player, commits: true)
    try await Task.sleep(for: .milliseconds(50))
    #expect(fixture.store.session.page(forTabID: popup) != nil)
    #expect(runtime.questions.isEmpty)
    #expect(offer(fixture, tab: popup) != nil)
  }

  /// The same question in a real page: true for a link, false after a reload, in a popup and for
  /// another address.
  @Test func theQuestionTellsALinkFromTheRest() async throws {
    let server = try LoopbackFileServer()
    let first = try await server.url().deletingLastPathComponent().appending(path: "page")
    let view = WKWebView()
    let popups = PopupKeeper()
    view.uiDelegate = popups
    defer { view.stopLoading() }
    view.load(URLRequest(url: first))
    try await waitUntil("The page loads") { !view.isLoading && view.url == first }
    #expect(try await ask(view, about: first))
    #expect(try await !ask(view, about: Self.player))
    view.reload()
    try await waitUntil("The reload ends") { !view.isLoading }
    #expect(try await !ask(view, about: first))

    _ = try await view.evaluateJavaScript("window.open('\(first)'); 0")
    try await waitUntil("The popup loads") {
      popups.opened?.url == first && popups.opened?.isLoading == false
    }
    #expect(try await !ask(try #require(popups.opened), about: first))
  }

  private func ask(_ view: WKWebView, about address: URL) async throws -> Bool {
    try await view.evaluateJavaScript(PageArrival.question(for: address)) as? Bool == true
  }

  // MARK: Site controls

  @Test(arguments: [SiteAction.clearCookiesAndReload, .clearSiteData], [false, true])
  func clearingASiteAlsoClearsItInWebKit(
    _ action: SiteAction, chromiumFails: Bool
  ) async throws {
    let store = WKWebsiteDataStore.nonPersistent()
    for host in ["earlier.example", "other.example"] {
      let cookie = HTTPCookie(properties: [
        .name: "session", .value: "1", .domain: host, .path: "/",
        .expires: Date(timeIntervalSinceNow: 3_600),
      ])
      await store.httpCookieStore.setCookie(try #require(cookie))
    }
    var used: Set<UUID> = []
    let runtime = ChromiumTabsRuntime()
    let fixture = try WebKitTabFixture(
      runtime: runtime,
      data: WebKitProfileData(
        savedStores: { Array(used) }, store: { _ in store }))
    used = [fixture.profileID]
    fixture.engine.reconcile()
    try await waitUntil("The tab opens") { fixture.engine.siteControlTarget != nil }
    let target = try #require(fixture.engine.siteControlTarget)
    runtime.clearFailure = chromiumFails ? CocoaError(.fileWriteUnknown) : nil
    if chromiumFails {
      await #expect(throws: CocoaError.self) {
        try await fixture.engine.perform(action, for: target)
      }
    } else {
      try await fixture.engine.perform(action, for: target)
    }
    #expect(await store.httpCookieStore.allCookies().map(\.domain) == ["other.example"])
  }

  private func openSiteInWebKit(_ fixture: WebKitTabFixture) async throws {
    let target = try #require(fixture.engine.siteControlTarget)
    #expect(fixture.engine.offersWebKit(for: target))
    try await fixture.engine.perform(.openInWebKit, for: target)
  }

  @Test func theUserSendsASiteToWebKitAndBackAgain() async throws {
    let (fixture, runtime) = try await fixture()
    let id = fixture.tab.id
    #expect(
      fixture.engine.pageEngine(for: Self.ordinary, profileID: fixture.profileID) == .chromium)
    for round in 1...2 {
      try await openSiteInWebKit(fixture)
      #expect(try await waitForWebKit(fixture).address == Self.ordinary)
      #expect(
        fixture.engine.pageEngine(for: Self.ordinary, profileID: fixture.profileID) == .webKit)
      // The way back shows every time, not only on the first visit of the site.
      #expect(fixture.engine.engineNotices[id]?.address == Self.ordinary, "round \(round)")
      fixture.engine.useChromium(insteadOfWebKitIn: id)
      #expect(!isInWebKit(fixture))
      #expect(address(fixture) == Self.ordinary)
    }
    #expect(runtime.navigated.isEmpty)
    #expect(
      fixture.store.session.selectedSpace.tabs.map(\.id) == [fixture.tab.id, fixture.other.id])
  }

  @Test func theSiteStaysInChromiumWhenTheUserStaysOnThePage() async throws {
    let (fixture, runtime) = try await fixture()
    runtime.asksBeforeClosing = true
    try await openSiteInWebKit(fixture)
    let dialog = runtime.askToLeave(fixture)
    fixture.store.resolveJavaScriptDialog(dialog, accepted: false, input: nil)
    #expect(!isInWebKit(fixture))
    #expect(
      fixture.engine.pageEngine(for: Self.ordinary, profileID: fixture.profileID) == .chromium)
  }

  @Test func webKitIsOfferedOnlyForWebPagesThatItMayOpen() async throws {
    let (fixture, _) = try await fixture()
    func offers(_ address: String) -> Bool {
      fixture.engine.offersWebKit(
        for: SiteControlTarget(
          tabID: fixture.tab.id, profileID: fixture.profileID, url: URL(string: address)!))
    }
    #expect(offers("https://video.example/"))
    for address in ["file:///tmp/page.html", "chrome://version", "about:blank", "data:text/html,1"]
    {
      #expect(!offers(address), "\(address)")
    }
    #expect(!offers("http://video.example/"))
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    #expect(offers("http://video.example/"))
  }

  @Test func aWindowThatDoesNotChooseOffersNoWebKit() async throws {
    let (fixture, _) = try await fixture(choosesEngine: false)
    let target = try #require(fixture.engine.siteControlTarget)
    #expect(!fixture.engine.offersWebKit(for: target))
    try await fixture.engine.perform(.openInWebKit, for: target)
    #expect(!isInWebKit(fixture))
  }

  // MARK: Notice

  @Test func theNoticeAppearsOncePerService() async throws {
    let (fixture, _) = try await fixture(at: Self.player)
    let id = fixture.tab.id
    #expect(fixture.engine.engineNotices[id]?.address == Self.player)
    fixture.engine.engineNoticeAppeared(for: id)
    #expect(fixture.engine.engineNotices[id]?.isAnnounced == true)
    fixture.engine.dismissEngineNotice(for: id)
    #expect(fixture.engine.engineNotices.isEmpty)
    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    #expect(fixture.engine.navigateCurrentPage(to: Self.player))
    _ = try await waitForWebKit(fixture)
    #expect(fixture.engine.engineNotices.isEmpty)
    #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
    #expect(fixture.engine.navigateCurrentPage(to: try #require(URL(string: "https://localhost/"))))
    _ = try await waitForWebKit(fixture)
    #expect(fixture.engine.engineNotices[id]?.address.host() == "localhost")
  }

  /// An agent or a Command-click can open a player behind, and close it before anybody looks.
  @Test func aNoticeThatNobodySawShowsAgain() async throws {
    let (fixture, _) = try await fixture(at: Self.player)
    let id = fixture.tab.id
    let notice = fixture.engine.engineNotices[id]
    #expect(notice != nil)
    for _ in 1...2 {
      #expect(fixture.engine.navigateCurrentPage(to: Self.ordinary))
      #expect(fixture.engine.engineNotices.isEmpty)
      #expect(fixture.engine.navigateCurrentPage(to: Self.player))
      _ = try await waitForWebKit(fixture)
      #expect(fixture.engine.engineNotices[id]?.kind == .usesWebKit(soundNeedsPress: false))
    }
    fixture.engine.engineNotices[fixture.other.id] = notice
    fixture.engine.engineNoticeAppeared(for: id)
    #expect(Array(fixture.engine.engineNotices.keys) == [id])
  }

  @Test func aPageThatFailedInWebKitDoesNotCoverTheOneInChromium() async throws {
    let (fixture, _) = try await fixture(at: Self.player)
    let id = fixture.tab.id
    fixture.store.nativeRendererGone(
      id, profileID: fixture.profileID, status: "crashed", exitCode: 0)
    #expect(fixture.store.rendererFailures[id] != nil)
    fixture.engine.useChromium(insteadOfWebKitIn: id)
    #expect(!isInWebKit(fixture))
    #expect(fixture.store.rendererFailures.isEmpty)
  }

  @Test func theNoticesButtonKeepsTheSiteInChromium() async throws {
    let (fixture, runtime) = try await fixture(at: Self.player)
    fixture.engine.useChromium(insteadOfWebKitIn: fixture.tab.id)
    #expect(!isInWebKit(fixture))
    #expect(address(fixture) == Self.player)
    #expect(runtime.opened == [fixture.tab.id.uuidString])
    #expect(fixture.engine.engineNotices.isEmpty)
    #expect(fixture.engine.pageEngine(for: Self.player, profileID: fixture.profileID) == .chromium)
  }
}

/// Chromium tabs that open, arrive at pages, answer questions and close, without an engine.
class ChromiumTabsRuntime: WebKitTestRuntime, @unchecked Sendable {
  nonisolated(unsafe) var owners: [String: String] = [:]
  nonisolated(unsafe) var profiles: [String: String] = [:]
  nonisolated(unsafe) var views: [String: NSView] = [:]
  nonisolated(unsafe) var navigated: [String] = []
  nonisolated(unsafe) var closed: [String] = []
  nonisolated(unsafe) var questions: [String] = []
  nonisolated(unsafe) var answer: String? = "true"
  nonisolated(unsafe) var answerDelay: Duration = .zero
  nonisolated(unsafe) var asksBeforeClosing = false
  nonisolated(unsafe) var wentBack = 0

  override func isWindowOpenID(_ windowID: String) -> Bool { true }
  override func windowID(forTabID tabID: String) -> String? { owners[tabID] }
  override func profileID(forTabID tabID: String) -> String? { profiles[tabID] }
  nonisolated(unsafe) var clearFailure: Error?
  override func goBack(inTabID tabID: String) { wentBack += 1 }
  override func clearCookies(
    forTabID tabID: String, profileID: String, completion: @escaping @MainActor (Error?) -> Void
  ) {
    MainActor.assumeIsolated { completion(clearFailure) }
  }
  override func reloadTabID(_ tabID: String, profileID: String, mode: ARCPageReloadMode) -> Bool {
    true
  }
  override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {}
  override func resolveJavaScriptDialogRequestID(
    _ requestID: String, accepted: Bool, input: String?
  ) {}

  override func openTabID(_ tabID: String, profileID: String, windowID: String, url: String) throws
  {
    try super.openTabID(tabID, profileID: profileID, windowID: windowID, url: url)
    owners[tabID] = windowID
    profiles[tabID] = profileID
    MainActor.assumeIsolated { views[tabID] = NSView() }
  }

  override func view(forTabID tabID: String) -> NSView? { views[tabID] }

  override func navigateTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) -> Bool {
    navigated.append(url)
    return true
  }

  override func closeTabID(_ tabID: String) {
    closed.append(tabID)
    if !asksBeforeClosing, let id = UUID(uuidString: tabID) { close(id) }
  }

  func close(_ id: UUID) {
    views[id.uuidString] = nil
    let window = owners.removeValue(forKey: id.uuidString)
    if let window { onTabClosed?(id.uuidString, window) }
  }

  override func evaluate(
    inTabID tabID: String, script: String, completion: @escaping (String?) -> Void
  ) {
    questions.append(script)
    let answer = answer
    let seconds =
      Double(answerDelay.components.attoseconds) / 1e18
      + Double(answerDelay.components.seconds)
    nonisolated(unsafe) let completion = completion
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { completion(answer) }
  }

  @MainActor
  func report(
    _ id: UUID, _ address: URL, back: Bool = false, commits: Bool = false,
    sameDocument: Bool = false
  ) {
    onTabChanged?(id.uuidString, address.absoluteString, "", false, back, false)
    if commits { onDocumentCommitted?(id.uuidString, profiles[id.uuidString] ?? "", sameDocument) }
  }

  @MainActor
  func openTab(_ id: UUID, at address: URL, from fixture: WebKitTabFixture) {
    owners[id.uuidString] = fixture.engine.windowID
    profiles[id.uuidString] = fixture.profileID.uuidString
    onNewTab?(
      id.uuidString, fixture.profileID.uuidString, address.absoluteString,
      fixture.tab.id.uuidString, true)
  }

  /// Asks "Leave this page?" and returns the name of the question.
  @MainActor
  func askToLeave(_ fixture: WebKitTabFixture) -> String {
    let id = UUID().uuidString
    onJavaScriptDialogRequest?([
      "id": id, "windowID": fixture.engine.windowID, "profileID": fixture.profileID.uuidString,
      "tabID": fixture.tab.id.uuidString,
      "pageURL": fixture.store.session.page(forTabID: fixture.tab.id)?.tab.url.absoluteString ?? "",
      "origin": "https://earlier.example", "dialogType": JavaScriptDialogKind.beforeUnload.rawValue,
      "message": "",
      "defaultPrompt": "",
    ])
    return id
  }
}

@MainActor
private final class PopupKeeper: NSObject, WKUIDelegate {
  var opened: WKWebView?

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    opened = WKWebView(frame: .zero, configuration: configuration)
    return opened
  }
}
