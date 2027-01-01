// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// Typed keys reach the page that is in front. The windows are never on screen; what macOS says
/// about the window in use is simulated, in the order in which it happens.
@Suite(.serialized, .keyboardTurn, .timeLimit(.minutes(1))) @MainActor
struct PageKeyboardTests {
  @Test(arguments: [false, true])
  func findTracksDocumentEvenWhenTheAddressArrivesFirst(commitFirst: Bool) async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let browser = try await fixture.browserWindow()
    let store = browser.context.store
    let tab = try #require(store.session.selectedPage?.tab)
    let id = tab.id.uuidString
    let profile = store.session.selectedSpace.profileID.uuidString
    store.onFindRequest = { _, _ in true }
    store.onStopFinding = { _ in }
    store.showPageFind()
    store.updatePageFindQuery("needle")
    if commitFirst { fixture.runtime.onDocumentCommitted?(id, profile, true) }
    fixture.runtime.onTabChanged?(id, "https://app.example/next?q=2", "Next", true, true, false)
    if !commitFirst { fixture.runtime.onDocumentCommitted?(id, profile, true) }
    #expect(store.pageFind?.query == "needle")
    #expect(store.keyboardHolder == .findField)
    store.showPageFind()
    fixture.runtime.onDocumentCommitted?(id, profile, false)
    #expect(store.pageFind == nil)
  }

  /// #4016: the click selects the tab while Notification Center still has the keyboard.
  @Test func aTabChosenWhileAnotherAppIsActiveGetsTheKeyboardWhenTheWindowComesBack() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let browser = try await fixture.browserWindow()
    let first = try #require(browser.context.store.session.selectedPage?.tab.id)
    browser.window.comeIntoUse()
    let second = fixture.addTab(to: browser.context, selected: true)
    #expect(
      await reaches(browser) { browser.window.firstResponder === fixture.keyView(of: second) })

    browser.window.inUse = false
    browser.context.store.selectPage(first)
    #expect(await reaches(browser) { fixture.shows(first) })
    #expect(browser.window.firstResponder !== fixture.keyView(of: first))

    browser.window.comeIntoUse()
    #expect(browser.window.firstResponder === fixture.keyView(of: first))
  }

  /// #4063: the popup is in use before its page arrives.
  @Test func aPopupThatTheUserOpenedGetsTheKeyboardForItsPage() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let popup = try fixture.popup(userGesture: true)
    #expect(await reaches(popup) { popup.window.shown == [.withKeyboard] })

    let page = fixture.addTab(to: popup.context, selected: true)
    #expect(await reaches(popup) { popup.window.firstResponder === fixture.keyView(of: page) })
  }

  /// A cross-origin navigation replaces the initial blank document's renderer inside the
  /// same outer page view. Neither the window nor the page enters the foreground again.
  @Test(arguments: [false, true])
  func aPopupHandsTheKeyboardToTheNewDocument(keepOldView: Bool) async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let popup = try fixture.popup(userGesture: true)
    let id = fixture.addTab(to: popup.context, selected: true)
    let page = try #require(fixture.runtime.pages[id.uuidString] as? PageStandIn)
    #expect(await reaches(popup) { popup.window.firstResponder === page.inner })
    await settle(popup)

    let replacement = PageStandIn.Inner(frame: page.bounds)
    page.addSubview(replacement)
    if keepOldView {
      page.inner.isHidden = true
      popup.window.makeFirstResponder(page.inner)
    } else {
      page.inner.removeFromSuperview()
    }
    let profile = popup.context.store.session.selectedSpace.profileID.uuidString
    fixture.runtime.onDocumentCommitted?(id.uuidString, profile, false)
    #expect(await reaches(popup) { popup.window.firstResponder === replacement })
  }

  @Test(arguments: [false, true])
  func aPopupTakesTheKeyboardFromItsHostingViewButNotAControl(control: Bool) async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let popup = try fixture.popup(userGesture: true)
    let id = fixture.addTab(to: popup.context, selected: true)
    let page = try #require(fixture.runtime.pages[id.uuidString] as? PageStandIn)
    #expect(await reaches(popup) { popup.window.firstResponder === page.inner })
    await settle(popup)

    // AppKit can leave the keyboard with an ancestor that accepts it when the old
    // renderer disappears. A control beside the page also accepts it and must keep it.
    let holder = PageStandIn.Inner(frame: page.bounds)
    popup.window.contentView?.addSubview(holder)
    if !control {
      popup.context.hosting.removeFromSuperview()
      holder.addSubview(popup.context.hosting)
      #expect(page.isDescendant(of: holder))
    }
    try #require(popup.window.makeFirstResponder(holder))
    try #require(popup.window.firstResponder === holder)
    let profile = popup.context.store.session.selectedSpace.profileID.uuidString
    fixture.runtime.onDocumentCommitted?(id.uuidString, profile, false)
    await settle(popup)
    #expect(popup.window.firstResponder === (control ? holder : page.inner))
  }

  /// Chromium can temporarily take the view back for native tab activation. Its
  /// acknowledgement puts it back after both the commit and the first layout.
  @Test func aPopupChecksTheDocumentWhenActivationReturnsItsPageLate() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let popup = try fixture.popup(userGesture: true)
    let id = fixture.addTab(to: popup.context, selected: true)
    let page = try #require(fixture.runtime.pages[id.uuidString] as? PageStandIn)
    #expect(await reaches(popup) { popup.window.firstResponder === page.inner })
    await settle(popup)
    let profile = popup.context.store.session.selectedSpace.profileID.uuidString
    popup.window.inUse = false
    fixture.runtime.onDocumentCommitted?(id.uuidString, profile, false)
    await settle(popup)
    #expect(fixture.runtime.focusReply == nil)
    page.removeFromSuperview()
    popup.window.comeIntoUse()
    fixture.runtime.onTabActivated?(id.uuidString, profile)
    #expect(await reaches(popup) { fixture.runtime.focusReply != nil })
    #expect(popup.window.firstResponder === page.inner)
  }

  enum PopupReply: CaseIterable {
    case focused, blurred, unknown, panelOpened, windowResigned, navigated
  }

  /// In #4476 AppKit still delivered keys to the very same view after the document
  /// reported a blur. Hold the answer until any competing change has taken effect.
  @Test(arguments: PopupReply.allCases)
  func aPopupRepairsOnlyTheCurrentDocumentsLostFocus(reply: PopupReply) async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let popup = try fixture.popup(userGesture: true)
    let id = fixture.addTab(to: popup.context, selected: true)
    let page = try #require(fixture.runtime.pages[id.uuidString] as? PageStandIn)
    #expect(await reaches(popup) { popup.window.firstResponder === page.inner })
    let profile = popup.context.store.session.selectedSpace.profileID.uuidString
    fixture.runtime.onDocumentCommitted?(id.uuidString, profile, false)
    try await waitUntil("The first popup document was asked about focus") {
      fixture.runtime.focusReply != nil
    }
    let answer = try #require(fixture.runtime.focusReply)
    fixture.runtime.focusReply = nil
    switch reply {
    case .panelOpened: popup.context.store.showCommand()
    case .windowResigned: popup.window.inUse = false
    case .navigated: fixture.runtime.onDocumentCommitted?(id.uuidString, profile, false)
    default: break
    }
    let calls = fixture.runtime.focusCalls
    answer(reply == .unknown ? nil : reply == .focused ? "true" : "false")
    if reply == .panelOpened {
      // SwiftUI mounts the field asynchronously. Check that it keeps focus after settling too.
      #expect(await reaches(popup) { popup.window.typesInto(CommandPanel.searchPrompt) })
    }
    await settle(popup)
    #expect(fixture.runtime.focusCalls == calls + (reply == .blurred ? 1 : 0))
    #expect(fixture.runtime.focusReply == nil)
    if reply == .panelOpened {
      #expect(popup.window.typesInto(CommandPanel.searchPrompt))
    } else if reply == .blurred {
      #expect(popup.window.firstResponder === page.inner)
    }
  }

  @Test func aPopupWithoutAGestureComesForwardWithoutTheKeyboard() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let popup = try fixture.popup(userGesture: false)
    let page = fixture.addTab(to: popup.context, selected: true)
    #expect(await reaches(popup) { fixture.shows(page) && !popup.window.shown.isEmpty })
    fixture.runtime.onWindowShowRequest?(popup.context.nativeID, true)
    #expect(await reaches(popup) { popup.window.shown.count == 2 })
    #expect(popup.window.shown == [.withoutKeyboard, .withoutKeyboard])
    #expect(popup.window.firstResponder !== fixture.keyView(of: page))

    popup.window.comeIntoUse()
    #expect(popup.window.firstResponder === fixture.keyView(of: page))
    popup.window.inUse = false
    fixture.runtime.onWindowShowRequest?(popup.context.nativeID, true)
    #expect(await reaches(popup) { popup.window.shown.last == .withKeyboard })
  }

  #if !SHAAR_APPSTORE
    @Test(arguments: [false, true])
    func aPopupOfAnAgentStaysBehindUnlessTheUserSeesItsPage(isSeen: Bool) async throws {
      let fixture = try KeyboardFixture()
      defer { fixture.cleanUp() }
      let browser = try await fixture.browserWindow()
      browser.window.comeIntoUse()
      let opener = fixture.addTab(to: browser.context, selected: isSeen)
      #expect(await reaches(browser) { fixture.shows(opener) == isSeen })

      AgentTabUse.shared.mark(opener, by: "Helper")
      let popup = try fixture.popup(userGesture: true)
      _ = fixture.addTab(to: popup.context, selected: true, opener: opener)
      AgentTabUse.shared.stop(opener)
      AgentTabUse.shared.allow(opener)
      fixture.runtime.onWindowShowRequest?(popup.context.nativeID, true)
      #expect(await reaches(popup) { popup.window.shown.count == 2 })
      let expected: KeyboardWindow.Showing = isSeen ? .withKeyboard : .behind
      #expect(popup.window.shown == [expected, expected])
      let inUse = fixture.host.workspace.workspace.focusedWindowID
      #expect(inUse == (isSeen ? popup.context.id : browser.context.id))

      popup.window.comeIntoUse()
      fixture.runtime.onWindowShowRequest?(popup.context.nativeID, true)
      #expect(await reaches(popup) { popup.window.shown.count == 3 })
      #expect(popup.window.shown.last == .withKeyboard)
    }
  #endif

  /// AppKit accepts the outer view of a page although no key arrives there.
  @Test func aPageWhoseOuterViewHasTheKeyboardGetsItForRealWhenTheWindowComesIntoUse()
    async throws
  {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let browser = try await fixture.browserWindow()
    let page = try #require(browser.context.store.session.selectedPage?.tab.id)
    #expect(await reaches(browser) { fixture.shows(page) })
    fixture.runtime.showsPages = false
    let outer = try #require(fixture.runtime.pages[page.uuidString])
    #expect(browser.window.makeFirstResponder(outer))
    #expect(browser.window.firstResponder === outer)

    browser.window.comeIntoUse()
    #expect(browser.window.firstResponder === fixture.keyView(of: page))
  }

  @Test func aWindowThatComesIntoUseLeavesATextFieldAlone() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let browser = try await fixture.browserWindow()
    let page = try #require(browser.context.store.session.selectedPage?.tab.id)
    #expect(await reaches(browser) { fixture.shows(page) })
    let field = NSTextField(string: "Name")
    browser.window.contentView?.addSubview(field)
    #expect(browser.window.makeFirstResponder(field))
    let holder = browser.window.firstResponder

    browser.window.comeIntoUse()
    await settle(browser)
    #expect(browser.window.firstResponder === holder)
  }

  @Test func anOpenPanelKeepsTheKeyboardWhenTheWindowComesIntoUse() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let browser = try await fixture.browserWindow()
    let page = try #require(browser.context.store.session.selectedPage?.tab.id)
    #expect(await reaches(browser) { fixture.shows(page) })
    browser.context.store.showCommand()
    browser.window.comeIntoUse()
    #expect(await reaches(browser) { browser.window.typesInto(CommandPanel.searchPrompt) })

    browser.context.store.dismissCommand()
    #expect(await reaches(browser) { browser.window.firstResponder === fixture.keyView(of: page) })
  }

  /// A page would see a `blur` and a `focus` that nobody caused.
  @Test func aPageThatHasTheKeyboardDoesNotLoseItForAMoment() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let browser = try await fixture.browserWindow()
    let id = try #require(browser.context.store.session.selectedPage?.tab.id)
    let page = try #require(fixture.runtime.pages[id.uuidString] as? PageStandIn)
    browser.window.comeIntoUse()
    #expect(await reaches(browser) { browser.window.firstResponder === page.keyView })
    await settle(browser)

    let losses = page.inner.losses
    browser.context.engine.focusPage(id)
    #expect(browser.window.firstResponder === page.keyView)
    #expect(page.inner.losses == losses)

    browser.window.makeFirstResponder(nil)
    browser.context.engine.focusPage(id)
    #expect(browser.window.firstResponder === page.keyView)
  }

  @Test func thePageThatChromiumMovesGetsTheKeyboardBack() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let browser = try await fixture.browserWindow()
    let page = try #require(browser.context.store.session.selectedPage?.tab)
    browser.window.comeIntoUse()
    #expect(
      await reaches(browser) { browser.window.firstResponder === fixture.keyView(of: page.id) })

    fixture.runtime.pages[page.id.uuidString]?.removeFromSuperview()
    #expect(browser.window.firstResponder === browser.window)
    let profile = browser.context.store.session.selectedSpace.profileID.uuidString
    fixture.runtime.onTabActivated?(page.id.uuidString, profile)
    #expect(
      await reaches(browser) { browser.window.firstResponder === fixture.keyView(of: page.id) })
  }

  @Test func aPrivatePageGetsTheKeyboardWhenItsWindowComesIntoUse() async throws {
    let tab = UUID()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(sourceProfileID: UUID(), firstTabID: tab))
    let runtime = KeyboardRuntime()
    let page = PageStandIn()
    runtime.pages[tab.uuidString] = page
    let session = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString, windowID: UUID().uuidString,
      firstTabID: tab, store: store)
    defer { session.stopSleepingTabWatch() }
    let window = KeyboardWindow()
    defer { window.close() }
    window.contentView = NSHostingView(
      rootView: PrivateBrowserPage(session: session, tabID: tab, isLive: true))
    window.contentView?.layoutSubtreeIfNeeded()
    #expect(page.window === window)
    #expect(window.firstResponder === window)

    window.comeIntoUse()
    #expect(window.firstResponder === page.keyView)
  }

  /// The page in its own fullscreen window (#4094). The displays share one Space here, so no
  /// native fullscreen starts.
  @Test func aPageInItsOwnWindowTakesAFreeKeyboardThereAndAfterItsReturn() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    let browser = try await fixture.browserWindow()
    let (context, window) = browser
    let page = try #require(context.store.session.selectedPage?.tab.id)
    #expect(await reaches(browser) { fixture.shows(page) })
    window.isOnScreen = true
    window.comeIntoUse()
    context.htmlFullscreen.detach()
    let fullscreen = HTMLFullscreenWindowController(
      host: context.pageWindows.host, displaysShareSpace: { true })
    context.htmlFullscreen = fullscreen
    fullscreen.attach(to: window)
    context.store.bindHTMLFullscreen(fullscreen)
    context.store.receiveHTMLFullscreen(page, active: true)
    #expect(await reaches(browser) { fullscreen.pageWindow != nil })
    let own = try #require(fullscreen.pageWindow as? KeyboardWindow)
    #expect(own.firstResponder === fixture.keyView(of: page))

    // The page loses the keyboard while another app is in use.
    window.inUse = false
    own.inUse = false
    own.makeFirstResponder(nil)
    own.comeIntoUse()
    #expect(own.firstResponder === fixture.keyView(of: page))

    context.store.exitHTMLFullscreen()
    #expect(await reaches(browser) { fullscreen.pageWindow == nil && fixture.shows(page) })
    window.inUse = false
    window.makeFirstResponder(nil)
    window.comeIntoUse()
    #expect(window.firstResponder === fixture.keyView(of: page))
  }

  /// A window that a page opened closes with its last tab, whichever engine shows that.
  @Test func aWindowThatAPageOpenedStaysWhileItsTabChangesTheEngine() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    _ = try await fixture.browserWindow()
    let context = try fixture.popup(userGesture: true).context
    let tab = fixture.addTab(to: context, selected: true)
    let engine = context.engine
    context.store.preferences.choosePageEngine(
      .webKit, forSite: "player.example", profileID: context.store.session.selectedSpace.profileID)

    #expect(engine.navigateCurrentPage(to: URL(string: "https://player.example/watch")!))
    try await waitUntil("The tab is in WebKit") { engine.webKitTabs.page(tab) != nil }
    #expect(!fixture.isAskedToClose(context))

    #expect(engine.navigateCurrentPage(to: URL(string: "https://ordinary.example/")!))
    #expect(engine.liveTabs.contains(tab))
    try await Task.sleep(for: .milliseconds(100))
    #expect(!fixture.isAskedToClose(context))

    #expect(engine.navigateCurrentPage(to: URL(string: "https://player.example/watch")!))
    try await waitUntil("The tab is in WebKit again") { engine.webKitTabs.page(tab) != nil }
    context.store.closeTab(tab)
    try await waitUntil("The empty window closes") { fixture.isAskedToClose(context) }
  }

  @Test func aWindowThatAPageOpenedStaysWhileItsTabRestarts() async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    _ = try await fixture.browserWindow()
    let context = try fixture.popup(userGesture: true).context
    let tab = fixture.addTab(to: context, selected: true)
    #expect(context.store.reloadCurrentPage(.newRenderer))
    #expect(!fixture.isAskedToClose(context))
    try await waitUntil("The page opens again") { context.engine.liveTabs.contains(tab) }
    #expect(!fixture.isAskedToClose(context))
  }

  @Test(arguments: [false, true])
  func aWindowThatAPageOpenedStaysWhileItsTabChangesTheProfile(inWebKit: Bool) async throws {
    let fixture = try KeyboardFixture()
    defer { fixture.cleanUp() }
    _ = try await fixture.browserWindow()
    let context = try fixture.popup(userGesture: true).context
    let (engine, store) = (context.engine, context.store)
    let tab = fixture.addTab(to: context, selected: true)
    let space = store.session.selectedSpace
    let player = try #require(URL(string: "https://player.example/watch"))
    let created = store.session.createProfile(name: "Work")
    let profile = try #require(created)
    if inWebKit {
      for id in [space.profileID, profile] {
        store.preferences.choosePageEngine(.webKit, forSite: "player.example", profileID: id)
      }
      #expect(engine.navigateCurrentPage(to: player))
      try await waitUntil("The tab is in WebKit") { engine.webKitTabs.page(tab) != nil }
    }

    let assigned = store.session.setSpaceProfile(space.id, to: profile)
    #expect(assigned)
    engine.discardReassignedTabs([tab])
    #expect(!fixture.isAskedToClose(context))
    try await waitUntil("The page opens in the other profile") {
      inWebKit
        ? engine.webKitTabs.page(tab)?.profileID == profile
        : engine.liveTabs.contains(tab)
          && fixture.runtime.tabProfiles[tab.uuidString] == profile.uuidString
    }
    #expect(!fixture.isAskedToClose(context))
  }

  /// Whether the state is reached.
  private func reaches(
    _ browser: (context: NativeBrowserContext, window: KeyboardWindow),
    _ state: @MainActor () -> Bool
  ) async -> Bool {
    await eventually {
      browser.window.contentView?.layoutSubtreeIfNeeded()
      return state()
    }
  }

  /// Lets SwiftUI and the main queue finish. The window stays off screen.
  private func settle(_ browser: (context: NativeBrowserContext, window: KeyboardWindow)) async {
    for _ in 0..<6 {
      browser.window.contentView?.layoutSubtreeIfNeeded()
      try? await Task.sleep(for: .milliseconds(25))
    }
  }
}

@MainActor
private final class KeyboardFixture {
  let root = FileManager.default.temporaryDirectory.appending(path: "keyboard-\(UUID())")
  let runtime = KeyboardRuntime()
  let host: NativeBrowserHost

  init() throws {
    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "https://app.example/")!)
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime),
      workspace: try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: root.appending(path: "workspace.json"),
          legacySessionURL: root.appending(path: "session.json")),
        initialSession: session),
      presentation: .visible, usesPrimaryWindow: false, keyWindow: { nil },
      screens: { [NSRect(x: 0, y: 0, width: 1600, height: 1000)] },
      revealWindows: { _ in })
    host.webKitStores = { WebKitStores { _ in .nonPersistent() } }
    host.textInputSessionGuard = TextInputSessionGuard(
      environment: UnlockedKeyboardTextInputEnvironment())
    try host.restore()
  }

  func browserWindow() async throws -> (context: NativeBrowserContext, window: KeyboardWindow) {
    let context = try #require(host.contexts.values.first)
    let tab = try #require(context.store.session.selectedPage?.tab)
    try #require(await eventually { runtime.tabWindows[tab.id.uuidString] != nil })
    show(tab.id, url: tab.url, in: context)
    return (context, try #require(runtime.windows[context.nativeID]))
  }

  func popup(userGesture: Bool) throws -> (context: NativeBrowserContext, window: KeyboardWindow) {
    let source = try #require(host.contexts.values.first)
    let profile = source.store.session.selectedSpace.profileID.uuidString
    let id = try #require(runtime.onWindowRequest?(profile, "popup", userGesture, nil))
    let context = try #require(host.contexts.values.first { $0.nativeID == id })
    return (context, try #require(runtime.windows[id]))
  }

  func addTab(
    to context: NativeBrowserContext, selected: Bool, opener: UUID? = nil
  ) -> UUID {
    let tab = UUID()
    let url = URL(string: "https://accounts.example/\(tab)")!
    runtime.tabWindows[tab.uuidString] = context.nativeID
    runtime.pages[tab.uuidString] = PageStandIn()
    let profile = context.store.session.selectedSpace.profileID.uuidString
    runtime.onNewTab?(
      tab.uuidString, profile, url.absoluteString, opener?.uuidString, selected)
    show(tab, url: url, in: context)
    return tab
  }

  /// Whether the host asked the engine to close the window of this context.
  func isAskedToClose(_ context: NativeBrowserContext) -> Bool {
    runtime.askedToClose.contains(context.nativeID)
  }

  func shows(_ tab: UUID) -> Bool {
    guard let page = runtime.pages[tab.uuidString] else { return false }
    return page.window != nil && !page.isHiddenOrHasHiddenAncestor
  }

  func keyView(of tab: UUID) -> NSView? { runtime.pages[tab.uuidString]?.keyView }

  func cleanUp() {
    host.detach()
    for window in runtime.windows.values {
      // An offscreen window never resigns key on its own. Release the shared editor
      // before the next test asks for it, even if a panel is still open.
      window.inUse = false
      window.makeFirstResponder(nil)
      window.contentView = nil
      window.close()
    }
    try? FileManager.default.removeItem(at: root)
  }

  private func show(_ tab: UUID, url: URL, in context: NativeBrowserContext) {
    let id = tab.uuidString
    runtime.tabWindows[id] = context.nativeID
    runtime.tabProfiles[id] = context.store.session.selectedSpace.profileID.uuidString
    if runtime.pages[id] == nil { runtime.pages[id] = PageStandIn() }
    runtime.onTabChanged?(id, url.absoluteString, "Page", false, false, false)
  }
}

/// Shaped like a page in the engine: the outer view takes no keys, the one inside does.
private final class PageStandIn: NSView {
  let inner = Inner(frame: NSRect(x: 0, y: 0, width: 400, height: 300))

  init() {
    super.init(frame: inner.frame)
    addSubview(inner)
  }

  required init?(coder: NSCoder) { nil }

  final class Inner: NSView {
    private(set) var losses = 0
    override var acceptsFirstResponder: Bool { true }
    override func resignFirstResponder() -> Bool {
      losses += 1
      return super.resignFirstResponder()
    }
  }
}

private final class KeyboardWindow: FieldTestWindow {
  enum Showing { case withKeyboard, withoutKeyboard, behind }
  var inUse = false
  var isOnScreen = false
  private(set) var shown: [Showing] = []

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    isReleasedWhenClosed = false
  }

  override var claimsKeyboard: Bool { inUse }
  override var isVisible: Bool { isOnScreen }
  override var isOnActiveSpace: Bool { isOnScreen }
  override var occlusionState: NSWindow.OcclusionState { isOnScreen ? .visible : [] }

  func comeIntoUse() {
    inUse = true
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: self)
  }

  override func makeKeyAndOrderFront(_ sender: Any?) {
    shown.append(.withKeyboard)
    comeIntoUse()
  }

  override func orderFront(_ sender: Any?) { shown.append(.withoutKeyboard) }
  override func orderBack(_ sender: Any?) { shown.append(.behind) }

  func typesInto(_ placeholder: String) -> Bool {
    ((firstResponder as? NSTextView)?.delegate as? NSTextField)?.placeholderString == placeholder
  }
}

private final class KeyboardRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: KeyboardWindow] = [:]
  var tabWindows: [String: String] = [:]
  var tabProfiles: [String: String] = [:]
  var pages: [String: NSView] = [:]
  var askedToClose: Set<String> = []
  var showsPages = true
  var focusCalls = 0
  var focusReply: ((String?) -> Void)?

  override func evaluate(
    inTabID tabID: String, script: String, completion: @escaping (String?) -> Void
  ) {
    if script == "document.hasFocus()" {
      focusReply = completion
    } else {
      completion(nil)
    }
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }
  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated { windows[windowID] = KeyboardWindow() }
  }
  override func closeWindowID(_ windowID: String) -> Bool {
    askedToClose.insert(windowID)
    return true
  }
  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
  override func windowID(forTabID tabID: String) -> String? { tabWindows[tabID] }
  override func profileID(forTabID tabID: String) -> String? { tabProfiles[tabID] }
  override func view(forTabID tabID: String) -> NSView? { pages[tabID] }
  override func view(
    forPrivateTabID tabID: String, windowID: String, contextID: String
  ) -> NSView? { pages[tabID] }
  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    tabWindows[tabID] = windowID
    tabProfiles[tabID] = profileID
  }
  override func closeTabID(_ tabID: String) {
    guard let window = tabWindows.removeValue(forKey: tabID) else { return }
    onTabClosed?(tabID, window)
  }
  override func discardTabID(_ tabID: String) { closeTabID(tabID) }
  override func activateTabID(_ tabID: String) {}

  /// Chromium refuses while the window is not in use. Otherwise it goes through the outer view to
  /// the one that takes keys, and stays with the outer view when it does not show the page here.
  override func focusTabID(_ tabID: String) {
    focusCalls += 1
    MainActor.assumeIsolated {
      guard let page = pages[tabID], let window = page.window, window.isKeyWindow else { return }
      window.makeFirstResponder(page)
      if showsPages { window.makeFirstResponder(page.keyView) }
    }
  }
}

/// Deterministic unlocked-desktop text input environment for `PageKeyboardTests` so a host Mac's
/// locked-screen `loginwindow` Secure Event Input never perturbs offscreen keyboard tests.
@MainActor
private final class UnlockedKeyboardTextInputEnvironment: TextInputSessionEnvironment {
  var isAppActive: Bool { true }
  var isSecureInputEnabled: Bool { false }
  var currentPID: Int32 { getpid() }
  var hasCurrentInputContext: Bool { false }
  var allWindows: [NSWindow] { [] }

  func isFirstResponderOwned(by pageView: NSView, in window: NSWindow) -> Bool {
    guard let responder = window.firstResponder as? NSView else { return false }
    return responder === pageView || responder.isDescendant(of: pageView)
  }

  func currentInputContextBelongs(to pageView: NSView) -> Bool { false }
  func currentInputContextBelongs(to window: NSWindow) -> Bool { false }
  func deactivateCurrentInputContext() {}
  func activateCurrentInputContext() {}
  func discardMarkedTextInCurrentInputContext() {}
  func endEditing(in window: NSWindow) { window.endEditing(for: nil) }
  func resignFirstResponder(in window: NSWindow) {
    if window.firstResponder !== window { _ = window.makeFirstResponder(nil) }
  }
  func updateWindows() {}
  func readSecureInputSnapshot() -> SecureInputSnapshot {
    SecureInputSnapshot(isEnabled: false, holderPID: nil, autoFillPanelPIDs: [])
  }
  func logWarning(_ message: String) {}
}
