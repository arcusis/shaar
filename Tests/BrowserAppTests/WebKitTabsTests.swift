// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Testing
import WebKit

@testable import ArcusisBrowser

private let dataPage = "data:text/html,<title>Data</title>"

@Suite(.serialized) @MainActor
struct WebKitTabsTests {
  private let server: LoopbackFileServer

  init() throws { server = try LoopbackFileServer() }

  // MARK: The switch and the choice of view

  @Test func nothingOpensWhileTheSwitchIsOff() throws {
    let fixture = try WebKitTabFixture(choosesEngine: false)
    #expect(!WebKitTabs().isEnabled)
    #expect(
      !fixture.engine.webKitTabs.open(
        fixture.tab.id, profileID: fixture.profileID, address: fixture.tab.url))
    #expect(fixture.engine.webKitTabs.ids.isEmpty)
  }

  @Test func aTabThatChromiumShowsStaysThere() throws {
    let fixture = try WebKitTabFixture()
    fixture.engine.liveTabs.insert(fixture.tab.id)
    #expect(
      !fixture.engine.webKitTabs.open(
        fixture.tab.id, profileID: fixture.profileID, address: fixture.tab.url))
  }

  @Test func aPrivateWindowNeverUsesTheProfilesStore() throws {
    let store = BrowserStore(privateSession: .fresh())
    let tab = BrowserTab(url: URL(string: "https://player.example/")!)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: WebKitTestRuntime()), store: store,
      webKitTabs: WebKitTabs(isEnabled: true, stores: WebKitStores { _ in .nonPersistent() }))
    defer { engine.suspensionTask?.cancel() }
    #expect(
      !engine.webKitTabs.open(
        tab.id, profileID: store.session.selectedSpace.profileID, address: tab.url))
    engine.webKitTabs.closeAll()
  }

  @Test func onlyTheWebKitTabGetsTheWebKitView() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    fixture.engine.reconcile()
    fixture.store.perform(
      .tab(space: fixture.store.session.selectedSpaceID, tab: fixture.other.id))
    try await waitUntil("Chromium opens the other tab") { !fixture.runtime.opened.isEmpty }
    #expect(fixture.runtime.opened == [fixture.other.id.uuidString])
    #expect(fixture.engine.pageView(for: fixture.tab.id) === page.view)
    #expect(fixture.engine.pageView(for: fixture.other.id) == nil)
    #expect(fixture.engine.liveTabs == [fixture.other.id])
    #expect(fixture.engine.shownTabs == [fixture.tab.id, fixture.other.id])
  }

  @Test func chromiumHasNoActiveTabWhileAWebKitTabIsSelected() async throws {
    let fixture = try WebKitTabFixture()
    try await fixture.open()
    fixture.engine.reconcile()
    try await waitUntil("The selection reaches Chromium") { fixture.runtime.clearedActiveTab > 0 }
    #expect(!fixture.runtime.activated.contains(fixture.tab.id.uuidString))
  }

  // MARK: State

  @Test func theTabNeverShowsTheEarlierPagesTitleOrAddress() async throws {
    let fixture = try WebKitTabFixture()
    let url = try #require(URL(string: "https://player.example/start"))
    #expect(
      fixture.engine.webKitTabs.open(fixture.tab.id, profileID: fixture.profileID, address: url))
    let opened = try #require(fixture.store.session.page(forTabID: fixture.tab.id)?.tab)
    #expect(opened.url == url)
    #expect(opened.title != "Earlier page")
  }

  @Test func addressTitleLoadingAndHistoryReachTheWindow() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    #expect(fixture.store.session.selectedPage?.tab.title == "Player")
    #expect(
      fixture.store.session.selectedPage?.tab.url.absoluteString == "https://player.example/")
    #expect(fixture.engine.pages[fixture.tab.id]?.canGoBack == false)

    try await fixture.show("<title>Second</title>", at: "https://player.example/2", in: page)
    #expect(fixture.store.session.selectedPage?.tab.title == "Second")
    #expect(fixture.engine.pages[fixture.tab.id]?.canGoBack == true)

    _ = try await page.view.evaluateJavaScript("history.pushState(null, '', '/3'); 0")
    try await waitUntil("The address follows the page") {
      fixture.store.session.selectedPage?.tab.url.absoluteString == "https://player.example/3"
    }
    fixture.engine.goBack(fixture.tab.id)
    try await waitUntil("Back works") {
      fixture.store.session.selectedPage?.tab.url.absoluteString == "https://player.example/2"
        && fixture.engine.pages[fixture.tab.id]?.canGoForward == true
    }
    fixture.engine.goForward(fixture.tab.id)
    try await waitUntil("Forward works") {
      fixture.store.session.selectedPage?.tab.url.absoluteString == "https://player.example/3"
    }
  }

  @Test func aSiteCannotShowAnotherSitesAddressBeforeThatPageArrives() async throws {
    let fixture = try WebKitTabFixture()
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    let page = try await fixture.open()
    let server = try LoopbackFileServer()
    let slow = try await server.url().deletingLastPathComponent().appending(path: "silent")
    _ = try await page.view.evaluateJavaScript("location.href = '\(slow)'; 0")
    try await waitUntil("The slow page starts to load") { page.view.url == slow }
    #expect(fixture.store.session.selectedPage?.tab.url.host() == "player.example")
    #expect(page.address.host() == "player.example")
    fixture.engine.webKitTabs.page(fixture.tab.id)?.stop()
    try await waitUntil("The slow page stops") { !page.view.isLoading }

    _ = try await page.view.evaluateJavaScript("window.open('\(slow)'); 0")
    try await waitUntil("The popup opens") { fixture.engine.webKitTabs.ids.count == 2 }
    let popup = try #require(
      fixture.engine.webKitTabs.page(fixture.store.session.selectedPage?.tab.id))
    try await waitUntil("The popup starts to load") { popup.view.url == slow }
    #expect(fixture.store.session.selectedPage?.tab.url.absoluteString == "about:blank")
  }

  /// Shows a page of `localhost`, then types the address of another site there.
  private func typeAddress(_ path: String, in fixture: WebKitTabFixture) async throws -> WebKitPage
  {
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    let typed = try await server.url().deletingLastPathComponent().appending(path: path)
    let page = try await fixture.open(
      "<title>On screen</title>", at: "http://localhost:\(typed.port ?? 0)/")
    #expect(fixture.engine.navigateCurrentPage(to: typed))
    #expect(fixture.store.session.selectedPage?.tab.url == typed)
    return page
  }

  private func waitForAddressOnScreen(in fixture: WebKitTabFixture) async throws {
    try await waitUntil("The address of the page on screen is back") {
      let tab = fixture.store.session.selectedPage?.tab
      return tab?.url.host() == "localhost" && tab?.title == "On screen"
    }
    #expect(fixture.store.rendererFailures.isEmpty)
  }

  @Test func aPageCannotStopTheLoadOfATypedAddress() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await typeAddress("silent", in: fixture)
    _ = try await page.view.evaluateJavaScript("setInterval(() => window.stop(), 1); 0")
    try await Task.sleep(for: .milliseconds(200))
    #expect(page.view.isLoading)
    #expect(fixture.engine.stopPage(page.tabID, profileID: fixture.profileID))
    try await waitForAddressOnScreen(in: fixture)
  }

  @Test func stopWorksBeforeTheTypedLoadHasBegun() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await typeAddress("silent", in: fixture)
    #expect(fixture.engine.stopPage(page.tabID, profileID: fixture.profileID))
    try await waitForAddressOnScreen(in: fixture)
    #expect(fixture.engine.pages[page.tabID]?.loading == false)
    try await waitUntil("WebKit gives the load up") { !page.view.isLoading }
    try await Task.sleep(for: .milliseconds(200))
    #expect(!page.view.isLoading)
    #expect(page.address.host() == "localhost")
    // The page itself may still open the address that was stopped.
    let typed = try await server.url().deletingLastPathComponent().appending(path: "silent")
    _ = try await page.view.evaluateJavaScript("location.href = '\(typed)'; 0")
    try await waitUntil("The page's own load begins") {
      page.view.url == typed && fixture.engine.pages[page.tabID]?.loading == true
    }
  }

  @Test func aTypedAddressGoesAwayWhenThePageOnScreenLoadsSomethingElse() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await typeAddress("silent", in: fixture)
    _ = try await page.view.evaluateJavaScript("location.href = '/own/silent'; 0")
    try await waitForAddressOnScreen(in: fixture)
  }

  @Test func aTypedAddressWithoutAPageGoesAway() async throws {
    let fixture = try WebKitTabFixture()
    _ = try await typeAddress("empty", in: fixture)
    try await waitForAddressOnScreen(in: fixture)
  }

  @Test(arguments: ["location.href = '\(dataPage)'", "window.open('\(dataPage)', '_self')"])
  func aSiteCannotShowADataPageUnderItsOwnAddress(_ script: String) async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    _ = try await page.view.evaluateJavaScript("\(script); 0")
    try await Task.sleep(for: .milliseconds(300))
    // WebKit names the address of a load before the app refuses it. The user never sees that one.
    let tab = try #require(fixture.store.session.selectedPage?.tab)
    #expect(tab.url.absoluteString == "https://player.example/")
    #expect(tab.title == "Player")
    try await waitUntil(
      "The refused load is over, WebKit is at \(page.view.url?.absoluteString ?? "no address")"
    ) {
      page.view.url?.absoluteString == "https://player.example/"
    }
    #expect(page.view.title == "Player")
    #expect(fixture.store.session.selectedPage?.tab.url == tab.url)
  }

  @Test func focusReturnsToThePage() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    // The window is never ordered in, so nothing shows.
    let window = WindowInUse(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: .borderless,
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(page.view)
    for giveKeyboard in [fixture.engine.focusPage, fixture.engine.takeFreeKeyboard] {
      window.makeFirstResponder(nil)
      giveKeyboard(fixture.tab.id)
      #expect((window.firstResponder as? NSView)?.isDescendant(of: page.view) == true)
    }
  }

  @Test func zoomBelongsToTheTab() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    #expect(fixture.engine.performPageZoomAction("in", tabID: fixture.tab.id))
    #expect(page.view.pageZoom == 1.1)
    #expect(fixture.engine.performPageZoomAction("reset", tabID: fixture.tab.id))
    #expect(page.view.pageZoom == 1)
    #expect(fixture.engine.performPageZoomAction("out", tabID: fixture.tab.id))
    #expect(page.view.pageZoom == 0.9)
    #expect(!fixture.engine.performPageZoomAction("sideways", tabID: fixture.tab.id))
    #expect(WebKitPage.zoomLevel(after: "in", from: 5) == 5)
    #expect(WebKitPage.zoomLevel(after: "out", from: 0.25) == 0.25)
  }

  // MARK: Find

  @Test func findSaysWhetherAMatchExistsAndNeverInventsACount() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    let store = fixture.store
    store.showPageFind()
    store.updatePageFindQuery("one")
    try await waitUntil("The match is found") { store.pageFind?.searching == false }
    #expect(store.pageFind?.status == PanelsL10n.string("Found"))
    #expect(store.pageFind?.canMove == true)
    let first = try await selectionStart(in: page)
    store.movePageFind(forward: true)
    try await waitUntil("The next match is found") { store.pageFind?.searching == false }
    #expect(try await selectionStart(in: page) != first)

    store.updatePageFindQuery("missing")
    try await waitUntil("The search ends") { store.pageFind?.searching == false }
    #expect(store.pageFind?.status == PanelsL10n.string("No matches"))
    #expect(store.pageFind?.canMove == false)
    store.dismissPageFind()
    #expect(page.findQuery == nil)
  }

  @Test func aLongerQueryKeepsTheCurrentMatch() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open("<p>player play</p>")
    let store = fixture.store
    store.showPageFind()
    store.updatePageFindQuery("pla")
    try await waitUntil("The match is found") { store.pageFind?.searching == false }
    store.updatePageFindQuery("play")
    try await waitUntil("The longer match is found") { store.pageFind?.searching == false }
    #expect(try await selectionStart(in: page) == 0)
  }

  private func selectionStart(in page: WebKitPage) async throws -> Int? {
    try await page.view.evaluateJavaScript("getSelection().getRangeAt(0).startOffset") as? Int
  }

  // MARK: Dialogs

  @Test func dialogsUseTheExistingSheetAndReturnTheAnswer() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    let answer = Task { try await page.view.evaluateJavaScript("prompt('Name?', 'A')") as? String }
    let dialog = try await shownDialog(in: fixture.store)
    #expect(dialog.kind == .prompt)
    #expect(dialog.message == "Name?")
    #expect(dialog.defaultPrompt == "A")
    #expect(dialog.origin == "https://player.example")
    fixture.store.resolveJavaScriptDialog(dialog.id, accepted: true, input: "B")
    #expect(try await answer.value == "B")

    let refusal = Task { try await page.view.evaluateJavaScript("confirm('Go?')") as? Bool }
    let question = try await shownDialog(in: fixture.store)
    fixture.store.resolveJavaScriptDialog(question.id, accepted: false, input: nil)
    #expect(try await refusal.value == false)
  }

  @Test func aPageThatIsNotSelectedCannotShowADialog() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    fixture.store.perform(
      .tab(space: fixture.store.session.selectedSpaceID, tab: fixture.other.id))
    #expect(try await page.view.evaluateJavaScript("confirm('Go?')") as? Bool == false)
    #expect(fixture.store.sheet == nil)
  }

  @Test func closingTheTabAnswersItsOpenDialog() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    var answers: [Bool] = []
    fixture.engine.webKitTabs.page(
      page, asks: WebKitDialog(kind: .confirm, message: "Go?", origin: "https://player.example")
    ) { accepted, _ in answers.append(accepted) }
    _ = try await shownDialog(in: fixture.store)
    fixture.store.closeTab(fixture.tab.id)
    #expect(answers == [false])
    #expect(fixture.store.sheet == nil)
  }

  private func shownDialog(in store: BrowserStore) async throws -> JavaScriptDialogRequest {
    var shown: JavaScriptDialogRequest?
    try await waitUntil("The dialog shows") {
      if case .javascriptDialog(let request) = store.sheet { shown = request }
      return shown != nil
    }
    return try #require(shown)
  }

  // MARK: Camera and microphone

  @Test func consentUsesTheExistingSheetAndIsRemembered() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    var answers: [Bool] = []
    let ask = {
      fixture.engine.webKitTabs.page(
        page, requests: [.camera, .microphone], for: "https://player.example"
      ) { answers.append($0) }
    }
    ask()
    let request = try #require(fixture.store.websitePermissionRequests.first)
    #expect(request.kinds == [.camera, .microphone])
    fixture.store.mediaDevices = MediaDeviceCatalog(
      cameras: [],
      microphones: try ["a", "b"].map {
        try #require(MediaCaptureDevice(id: $0, name: $0))
      })
    #expect(
      WebsitePermissionConsent(store: fixture.store, request: request).devicePickerKinds.isEmpty)
    fixture.store.resolveWebsitePermission(request.id, accepted: true)
    #expect(answers == [true])
    #expect(Set(fixture.runtime.savedSettings.map(\.kind)) == ["camera", "microphone"])
    ask()
    #expect(answers == [true, true])
    #expect(fixture.store.sheet == nil)
  }

  @Test func refusingOrLeavingThePageDeniesCapture() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    var answers: [Bool] = []
    let ask = {
      fixture.engine.webKitTabs.page(page, requests: [.camera], for: "https://player.example") {
        answers.append($0)
      }
    }
    ask()
    fixture.store.resolveWebsitePermission(
      try #require(fixture.store.websitePermissionRequests.first?.id), accepted: false)
    #expect(answers == [false])
    ask()
    try await fixture.show("<title>Next</title>", at: "https://player.example/2", in: page)
    #expect(answers == [false, false])
    #expect(fixture.store.websitePermissionRequests.isEmpty)
    #expect(fixture.runtime.savedSettings.isEmpty)
  }

  // MARK: Failures

  @Test func aPageRecoversAfterItsProcessEnds() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    // The process ID is not public, so only a test may read it. This page alone uses the process.
    let process = try #require(page.view.value(forKey: "_webProcessIdentifier") as? pid_t)
    try #require(process > 0)
    #expect(kill(process, SIGKILL) == 0)
    try await waitUntil("The failure shows") {
      fixture.store.rendererFailures[fixture.tab.id] != nil
    }
    let failure = try #require(fixture.store.rendererFailures[fixture.tab.id])
    #expect(failure.title == PanelsL10n.string("This page stopped working"))
    #expect(failure.pageURL.absoluteString == "https://player.example/")
    #expect(fixture.engine.pages[fixture.tab.id]?.loading == false)
    #expect(fixture.store.canReloadFailure(failure.id))
    try await fixture.show("<title>Back</title>", at: "https://player.example/", in: page)
    #expect(fixture.store.rendererFailures[fixture.tab.id] == nil)
    #expect(fixture.store.session.selectedPage?.tab.title == "Back")
  }

  @Test(arguments: [true, false])
  func aPageThatCannotLoadSaysSoAndBackReturnsToThePageBefore(secureOnly: Bool) async throws {
    let fixture = try WebKitTabFixture()
    fixture.store.preferences.setHttpsOnlyMode(secureOnly, for: fixture.profileID)
    let page = try await fixture.open()
    // Not a port that WebKit itself blocks: on macOS 26 that ends in an empty page, not a failure.
    let server = try LoopbackFileServer()
    let unreachable = try await server.secureURL()
    #expect(fixture.engine.navigateCurrentPage(to: unreachable))
    try await waitUntil("The failure shows") {
      fixture.store.rendererFailures[fixture.tab.id] != nil
    }
    let failure = try #require(fixture.store.rendererFailures[fixture.tab.id])
    #expect(failure.title == PanelsL10n.string("This page could not be opened"))
    #expect(failure.pageURL == unreachable)
    #expect(fixture.store.session.selectedPage?.tab.url == unreachable)
    #expect(fixture.engine.pages[fixture.tab.id]?.canGoBack == true)

    #expect(fixture.store.reloadFailedPage(failure.id))
    try await waitUntil("Reload tries the same address again") {
      fixture.store.rendererFailures[fixture.tab.id].map { $0.id != failure.id } == true
    }
    #expect(fixture.store.session.selectedPage?.tab.url == unreachable)

    fixture.engine.goBack(fixture.tab.id)
    #expect(fixture.store.rendererFailures[fixture.tab.id] == nil)
    #expect(fixture.store.session.selectedPage?.tab.title == "Player")
    #expect(page.address.absoluteString == "https://player.example/")
  }

  @Test func stoppedLoadsAndDownloadsAreNotFailures() {
    #expect(!WebKitPage.isLoadFailure(URLError(.cancelled)))
    #expect(!WebKitPage.isLoadFailure(NSError(domain: "WebKitErrorDomain", code: 102)))
    #expect(WebKitPage.isLoadFailure(URLError(.cannotFindHost)))
    #expect(WebKitPage.isLoadFailure(URLError(.serverCertificateUntrusted)))
  }

  // MARK: Popups, links and closing

  @Test func aPopupIsAConnectedWebKitTabThatCanCloseItself() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    _ = try await page.view.evaluateJavaScript("window.child = window.open('about:blank'); 0")
    try await waitUntil("The popup opens") { fixture.engine.webKitTabs.ids.count == 2 }
    let id = try #require(fixture.store.session.selectedPage?.tab.id)
    #expect(id != fixture.tab.id)
    let popup = try #require(fixture.engine.webKitTabs.page(id))
    #expect(
      popup.view.configuration.websiteDataStore === page.view.configuration.websiteDataStore)
    #expect(try await popup.view.evaluateJavaScript("window.opener !== null") as? Bool == true)
    #expect(!fixture.runtime.opened.contains(id.uuidString))
    _ = try await popup.view.evaluateJavaScript("window.close(); 0")
    try await waitUntil("The popup closes") { fixture.engine.webKitTabs.ids == [fixture.tab.id] }
    #expect(fixture.store.session.page(forTabID: id) == nil)
  }

  struct LinkClick {
    var flags: NSEvent.ModifierFlags = []
    var middle = false
    var opensTab = true
    var inFront = false
  }

  @Test(arguments: [
    LinkClick(flags: .command), LinkClick(flags: [.command, .shift], inFront: true),
    LinkClick(middle: true), LinkClick(flags: .shift, middle: true, inFront: true),
    LinkClick(opensTab: false),
  ])
  func aLinkOpensInATabOfItsOwnAsInChromium(click: LinkClick) async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    let target = try await server.secureURL()
    try await fixture.click(linkTo: target, in: page, with: click.flags, middle: click.middle)
    guard click.opensTab else {
      try await waitUntil("The page itself goes there") { page.address == target }
      #expect(fixture.engine.webKitTabs.ids == [fixture.tab.id])
      return
    }
    try await waitUntil("The tab opens") { fixture.engine.webKitTabs.ids.count == 2 }
    let id = try #require(fixture.engine.webKitTabs.ids.first { $0 != fixture.tab.id })
    #expect(fixture.store.session.page(forTabID: id)?.tab.url == target)
    #expect((fixture.store.session.selectedPage?.tab.id == id) == click.inFront)
    #expect(page.address.absoluteString == "https://player.example/links")
  }

  @Test func aPlainLinkInATabOfItsOwnGoesToChromium() async throws {
    let fixture = try WebKitTabFixture()
    fixture.store.preferences.setHttpsOnlyMode(true, for: fixture.profileID)
    let page = try await fixture.open()
    let plain = try #require(URL(string: "http://plain.example/"))
    try await fixture.click(linkTo: plain, in: page, with: [.command, .shift])
    try await waitUntil("Chromium opens the tab") {
      fixture.store.session.selectedPage.map {
        fixture.runtime.opened.contains($0.tab.id.uuidString) && $0.tab.url == plain
      } == true
    }
    #expect(fixture.engine.webKitTabs.ids == [fixture.tab.id])
  }

  @Test func anUnacknowledgedClickFailsAtTheLink() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    // Suppress both navigation and the fixture's click listener.
    let intercept = """
      document.querySelector('a').addEventListener('click', event => {
        event.preventDefault();
        event.stopImmediatePropagation();
      })
      """
    await #expect(throws: WebKitTabFixture.UnacknowledgedClick.self) {
      try await fixture.click(linkTo: page.address, in: page, after: intercept)
    }
  }

  @Test func webKitFindTracksHistoryAndClosesOnReplacement() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    let store = fixture.store
    store.showPageFind()
    store.updatePageFindQuery("one")
    _ = try await page.view.evaluateJavaScript("history.pushState({}, '', '/chapter?q=2')")
    try await waitUntil("The address changes") {
      store.session.selectedPage?.tab.url.path == "/chapter"
    }
    #expect(store.pageFind?.query == "one")
    #expect(store.keyboardHolder == .findField)
    store.showPageFind()
    try await fixture.show("<title>Replacement</title>", at: page.address.absoluteString, in: page)
    #expect(store.pageFind == nil)
    store.showPageFind()
    page.showFailedLoad(of: page.address)
    #expect(store.pageFind == nil)
  }

  /// Only its page can open such an address, so the click opens it there.
  @Test(arguments: [NSEvent.ModifierFlags.command, []], [true, false])
  func aBlobLinkOpensInThePageItself(
    flags: NSEvent.ModifierFlags, secureOnly: Bool
  ) async throws {
    let fixture = try WebKitTabFixture()
    fixture.store.preferences.setHttpsOnlyMode(secureOnly, for: fixture.profileID)
    let page = try await fixture.open()
    let blob = "new Blob(['<title>Blob</title>'], { type: 'text/html' })"
    try await fixture.click(
      linkTo: page.address, in: page, with: flags,
      after: "document.querySelector('a').href = URL.createObjectURL(\(blob))")
    // WebKit can suspend an offscreen page between the click and the navigation.
    var nextWake = ContinuousClock.now + .seconds(1)
    try await waitUntil("The page shows it") {
      if page.view.url?.scheme == "blob" { return true }
      if ContinuousClock.now >= nextWake {
        page.view.evaluateJavaScript("0", completionHandler: nil)
        nextWake = ContinuousClock.now + .seconds(1)
      }
      return false
    }
    #expect(fixture.engine.webKitTabs.ids == [fixture.tab.id])
  }

  @Test func aLinkToAnotherAppIsRefusedWithAMessage() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    _ = try await page.view.evaluateJavaScript("location.href = 'tel:123'; 0")
    try await waitUntil("The message shows") { fixture.store.toast != nil }
    #expect(
      fixture.store.toast == PanelsL10n.string("This page cannot open links in other apps."))
    #expect(page.address.absoluteString == "https://player.example/")
    #expect(WebKitPage.opensInPage(URL(string: "HTTPS://player.example")))
    #expect(!WebKitPage.opensInPage(URL(string: "file:///etc/hosts")))
  }

  @Test func closingTheTabEndsItsPage() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    fixture.store.closeTab(fixture.tab.id)
    #expect(fixture.store.session.page(forTabID: fixture.tab.id) == nil)
    #expect(fixture.engine.webKitTabs.ids.isEmpty)
    #expect(fixture.engine.pages[fixture.tab.id] == nil)
    #expect(page.view.navigationDelegate == nil)
  }

  /// The window may hold the view for a while after its tab has closed.
  @Test func aClosedPageRunsNoMoreScriptsWhileItsViewIsStillHeld() async throws {
    let fixture = try WebKitTabFixture()
    let view = try await fixture.open().view
    _ = try await view.evaluateJavaScript("window.stillHere = true")
    fixture.store.closeTab(fixture.tab.id)
    var isGone = false
    for _ in 0..<200 where !isGone {
      try await Task.sleep(for: .milliseconds(10))
      isGone = try await view.evaluateJavaScript("window.stillHere !== true") as? Bool == true
    }
    #expect(isGone)
  }

  @Test func deletingAProfileClosesItsPages() async throws {
    let fixture = try WebKitTabFixture()
    try await fixture.open()
    await fixture.engine.prepareForProfileDeletion(fixture.profileID)
    #expect(fixture.engine.webKitTabs.ids.isEmpty)
  }

  // MARK: What is off, and the page's settings

  @Test func whatOnlyChromiumOffersIsOffForTheTab() async throws {
    let fixture = try WebKitTabFixture()
    #expect(fixture.engine.selectedPageIsChromium)
    let page = try await fixture.open()
    #expect(!fixture.engine.selectedPageIsChromium)
    #expect(fixture.engine.siteControlTarget == nil)
    let candidate = fixture.engine.sleepingCandidates(in: fixture.store).first {
      $0.id == fixture.tab.id
    }
    #expect(candidate?.isLive != true)
    #expect(!fixture.engine.performMedia(.setVolume(0.5), tabID: fixture.tab.id))
    #expect(!ChromiumPageContainerView().usesFallbackMenu(for: page.view, lookup: { _ in nil }))
    let dead = NSMenuItem()
    dead.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierDownloadImage")
    #expect(WebKitPageView.isDeadItem(dead))
    #expect(!WebKitPageView.isDeadItem(NSMenuItem()))
  }

  @Test func thePageKeepsWebKitsSafeDefaults() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open()
    #expect(!page.view.isInspectable)
    let configuration = page.view.configuration
    #expect(!configuration.preferences.javaScriptCanOpenWindowsAutomatically)
    #expect(
      configuration.defaultWebpagePreferences.preferredHTTPSNavigationPolicy
        == .errorOnFailure)
    let open = WebKitPageSetup.configuration(store: .nonPersistent(), secureConnectionsOnly: false)
    #expect(open.defaultWebpagePreferences.preferredHTTPSNavigationPolicy == .keepAsRequested)
    let agent = try await page.view.evaluateJavaScript("navigator.userAgent") as? String
    #expect(agent?.hasSuffix(WebKitPageSetup.userAgentSuffix) == true)
    #expect(
      WebKitPageSetup.userAgentSuffix.wholeMatch(of: /Version\/[0-9.]+ Safari\/605\.1\.15/) != nil)
  }
}

/// Never on screen, so macOS would not say that it is in use.
private final class WindowInUse: NSWindow {
  override var isKeyWindow: Bool { true }
}
