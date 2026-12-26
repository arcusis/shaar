// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct PrivateOpenedTabsTests {
  private let runtime = OpenedTabsRuntime()

  private func makeHost(
    presentsWindows: Bool = false, bringForward: @escaping (NSWindow) -> Void = { _ in },
    floatingWindowIsInUse: @escaping () -> Bool = { true }
  ) throws -> (host: PrivateBrowserHost, owner: PrivateBrowserHost.Owner, first: UUID) {
    let profile = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: presentsWindows, bringForward: bringForward,
      floatingWindowIsInUse: floatingWindowIsInUse, sourceProfileID: { profile })
    host.installCallbacks()
    try host.openWindow()
    let owner = try #require(host.ownedWindows.first)
    return (host, owner, try #require(owner.store.session.selectedPage?.tab.id))
  }

  private func open(
    _ address: String = "https://example.com/page", tab: UUID = UUID(), opener: UUID? = nil,
    foreground: Bool = true, in owner: PrivateBrowserHost.Owner
  ) -> UUID? {
    let shown = runtime.onPrivateTabOpened?(
      owner.contextID, owner.windowID, tab.uuidString, address, opener?.uuidString, foreground)
    return shown == true ? tab : nil
  }

  @Test func pageOpensAsTheSelectedTabOfItsOwnWindow() throws {
    let (host, owner, first) = try makeHost()
    defer { host.detach() }
    try host.openWindow()
    let other = try #require(host.ownedWindows.first { $0.windowID != owner.windowID })

    let tab = try #require(open(opener: first, in: owner))
    #expect(owner.store.tabs.map(\.id) == [first.uuidString, tab.uuidString])
    #expect(owner.store.selectedTab?.url == "https://example.com/page")
    #expect(owner.page.liveTabs == [first, tab])
    #expect(other.store.tabs.count == 1)
  }

  @Test func openedTabIsAttachedOnTheNextTurn() async throws {
    let first = UUID()
    let store = BrowserStore(
      privateSession: try .privateWindow(sourceProfileID: UUID(), firstTabID: first))
    let page = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString, windowID: UUID().uuidString,
      firstTabID: first, store: store)
    defer { page.stopSleepingTabWatch() }
    let background = UUID()
    let foreground = UUID()
    let address = "https://example.com/page"

    #expect(page.tabOpened(background, url: address, openerID: first, foreground: false))
    try await Task.sleep(for: .milliseconds(30))
    #expect(store.session.selectedPage?.tab.id == first)
    #expect(runtime.selectedTabs.isEmpty)

    #expect(page.tabOpened(foreground, url: address, openerID: first, foreground: true))
    #expect(store.session.selectedPage?.tab.id == foreground)
    // Chromium may still be inserting the tab.
    #expect(runtime.selectedTabs.isEmpty)
    try await Task.sleep(for: .milliseconds(30))
    #expect(runtime.selectedTabs == [foreground.uuidString])
    #expect(page.liveTabs == [first, background, foreground])
    #expect(runtime.openedTabs.isEmpty)
    #expect(runtime.closedTabs.isEmpty)
  }

  @Test(arguments: ["about:blank", "blob:https://example.com/3f0c"])
  func startPageDoesNotCoverAnOpenedPage(address: String) throws {
    let (host, owner, _) = try makeHost()
    defer { host.detach() }
    #expect(owner.store.showsStartPage)
    let tab = try #require(open(address, in: owner))
    #expect(owner.store.selectedTab?.id == tab.uuidString)
    #expect(!owner.store.showsStartPage)

    owner.page.tabChanged(
      tab, url: "chrome://newtab/", title: "", loading: false, back: false, forward: false)
    #expect(owner.store.showsStartPage)
  }

  @Test func sourceOfAPageOpensInItsWindow() throws {
    let (host, owner, first) = try makeHost()
    defer { host.detach() }
    let address = "view-source:https://example.com/"
    let tab = try #require(open(address, opener: first, in: owner))
    #expect(owner.store.selectedTab?.id == tab.uuidString)
    #expect(owner.store.selectedTab?.url == address)
    #expect(!owner.store.showsStartPage)
  }

  @Test func aNewTabHasANameAndABlankPageOfAWebsiteKeepsItsAddress() throws {
    let (host, owner, first) = try makeHost()
    defer { host.detach() }
    let store = owner.store
    #expect(store.selectedTab?.title == "New tab")
    owner.page.tabChanged(
      first, url: "about:blank", title: "", loading: false, back: false, forward: false)
    #expect(store.selectedTab?.title == "New tab")
    store.openTab()
    #expect(store.selectedTab?.title == "New tab")

    let opened = try #require(open("about:blank", in: owner))
    #expect(store.selectedTab?.title == "about:blank")
    store.showAddressEditor(tabID: opened)
    #expect(store.commandQuery == "about:blank")

    owner.page.tabChanged(
      first, url: "https://example.com/page", title: "", loading: false, back: false,
      forward: false)
    #expect(store.session.page(forTabID: first)?.tab.title == "example.com")
  }

  @Test func theAddressFieldNamesNoAddressOnTheStartPage() throws {
    let tab = UUID()
    let store = BrowserStore(
      privateSession: try .privateWindow(sourceProfileID: UUID(), firstTabID: tab))
    let field = UnseenPage(PageAddressField(store: store), size: NSSize(width: 400, height: 40))
    defer { field.close() }
    #expect(field.elements.contains { $0.role == .button && $0.text == CommandPanel.searchPrompt })

    store.nativeTabChanged(tab, url: URL(string: "https://example.com/page")!, title: "Page")
    field.settle()
    #expect(field.elements.contains { $0.role == .button && $0.text.contains("example.com/page") })
  }

  @Test func pagesForAClosedWindowOrDuringQuitAreNotShown() throws {
    let (host, owner, first) = try makeHost()
    #expect(open(tab: first, in: owner) == nil)
    #expect(open("file:///tmp/page.html", in: owner) == nil)
    runtime.quits = true
    #expect(open(in: owner) == nil)
    runtime.quits = false
    let opened = runtime.onPrivateTabOpened
    runtime.onPrivateWindowClosed?(owner.contextID, owner.windowID)
    #expect(runtime.cancelledDownloadContexts == [owner.contextID])
    #expect(host.ownedWindows.isEmpty)
    #expect(
      opened?(
        owner.contextID, owner.windowID, UUID().uuidString, "https://example.com/", nil, true)
        == false)
    #expect(!owner.page.tabOpened(UUID(), url: "about:blank", openerID: nil, foreground: true))
    #expect(owner.store.tabs.map(\.id) == [first.uuidString])
    host.detach()
    #expect(runtime.onPrivateTabOpened == nil)
    #expect(runtime.onPrivateTabActivationRequest == nil)
  }

  @Test func droppedFileOpensNoTab() throws {
    let (host, owner, first) = try makeHost()
    defer { host.detach() }
    owner.store.perform(.open(URL(filePath: "/tmp/page.html")))
    #expect(owner.store.tabs.map(\.id) == [first.uuidString])
    owner.store.perform(.open(try #require(URL(string: "https://example.com/"))))
    #expect(owner.store.tabs.count == 2)
  }

  @Test func devToolsPageOpensNoTab() throws {
    let (host, owner, first) = try makeHost()
    defer { host.detach() }
    let devTools = try #require(URL(string: "devtools://devtools/bundled/js_app.html?ws=127.0.0.1"))
    let page = try #require(URL(string: "https://example.com/"))
    let profile = owner.store.session.selectedSpace.profileID
    #expect(!owner.store.openDevToolsRequestedTab(devTools, sourceTabID: first, profileID: profile))
    owner.store.perform(.open(devTools))
    #expect(owner.store.tabs.map(\.id) == [first.uuidString])
    #expect(owner.store.openDevToolsRequestedTab(page, sourceTabID: first, profileID: profile))
    #expect(owner.store.tabs.count == 2)

    let regular = BrowserStore()
    regular.perform(.open(page))
    let tab = try #require(regular.session.selectedPage?.tab.id)
    #expect(
      regular.openDevToolsRequestedTab(
        devTools, sourceTabID: tab, profileID: regular.session.selectedSpace.profileID))
  }

  @Test func requestedTabReturnsWithItsWindow() throws {
    var broughtForward: [NSWindow] = []
    let (host, owner, first) = try makeHost(bringForward: { broughtForward.append($0) })
    let tab = try #require(open(opener: first, in: owner))
    let request = try #require(runtime.onPrivateTabActivationRequest)
    request(owner.contextID, UUID().uuidString, first.uuidString)
    request(UUID().uuidString, owner.windowID, first.uuidString)
    request(owner.contextID, owner.windowID, UUID().uuidString)
    #expect(owner.store.session.selectedPage?.tab.id == tab)
    request(owner.contextID, owner.windowID, first.uuidString)
    #expect(owner.store.session.selectedPage?.tab.id == first)
    #expect(runtime.selectedTabs.last == first.uuidString)
    // This host presents no windows.
    #expect(broughtForward.isEmpty)
    host.detach()
    request(owner.contextID, owner.windowID, tab.uuidString)
    #expect(owner.store.session.selectedPage?.tab.id == first)
  }

  @Test func requestedTabBringsOnlyItsOwnWindowForward() throws {
    var broughtForward: [NSWindow] = []
    let (host, owner, first) = try makeHost(
      presentsWindows: true, bringForward: { broughtForward.append($0) })
    defer { host.detach() }
    try host.openWindow()
    let request = try #require(runtime.onPrivateTabActivationRequest)
    request(owner.contextID, owner.windowID, UUID().uuidString)
    #expect(broughtForward.isEmpty)
    request(owner.contextID, owner.windowID, first.uuidString)
    #expect(broughtForward.count == 1)
    #expect(broughtForward.first === owner.window)
  }

  @Test func pageThatAsksForItsTabBringsNoWindowForward() throws {
    var broughtForward: [NSWindow] = []
    let (host, owner, first) = try makeHost(
      presentsWindows: true, bringForward: { broughtForward.append($0) },
      floatingWindowIsInUse: { false })
    defer { host.detach() }
    let tab = try #require(open(opener: first, in: owner))
    #expect(owner.store.session.selectedPage?.tab.id == tab)
    runtime.onPrivateTabActivationRequest?(owner.contextID, owner.windowID, first.uuidString)
    #expect(owner.store.session.selectedPage?.tab.id == first)
    #expect(broughtForward.isEmpty)
  }

  @Test func onlyAWindowTheUserCanReachComesForward() {
    let window = UnorderedWindow.make()
    var activations = 0
    window.bringForward { activations += 1 }
    #expect(activations == 0)
    #expect(window.keyRequests == 0)
    window.reportsMiniaturized = true
    window.bringForward { activations += 1 }
    #expect(activations == 1)
    #expect(window.keyRequests == 1)
    #expect(!window.reportsMiniaturized)
  }
}

/// Never appears on screen, whatever it is asked to do.
@MainActor
private final class UnorderedWindow: NSWindow {
  var reportsMiniaturized = false
  var keyRequests = 0

  static func make() -> UnorderedWindow {
    let window = UnorderedWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .closable],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    return window
  }

  override var isMiniaturized: Bool { reportsMiniaturized }
  override func makeKeyAndOrderFront(_ sender: Any?) { keyRequests += 1 }
  override func deminiaturize(_ sender: Any?) { reportsMiniaturized = false }
}

private final class OpenedTabsRuntime: ARCChromiumRuntime {
  nonisolated(unsafe) var windows: [String: NSWindow] = [:]
  nonisolated(unsafe) var quits = false
  nonisolated(unsafe) var openedTabs: [String] = []
  nonisolated(unsafe) var selectedTabs: [String] = []
  nonisolated(unsafe) var closedTabs: [String] = []

  override var isQuitting: Bool { quits }

  override func createPrivateContextID(
    _ contextID: String, sourceProfileID: String,
    completion: @escaping @MainActor @Sendable (Bool, Error?) -> Void
  ) {
    completion(true, nil)
  }

  override func createPrivateWindowID(
    _ windowID: String, contextID: String, tabID: String, url: String
  ) throws {
    windows[windowID] = MainActor.assumeIsolated { UnorderedWindow.make() }
  }

  override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
    windows[windowID]
  }

  override func hostView(forPrivateWindowID windowID: String, contextID: String) -> NSView? {
    let window = windows[windowID]
    return MainActor.assumeIsolated { window?.contentView }
  }

  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {
    openedTabs.append(tabID)
  }

  override func selectPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    selectedTabs.append(tabID)
    return true
  }

  override func closePrivateTabID(
    _ tabID: String, windowID: String, contextID: String,
    completion: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    closedTabs.append(tabID)
  }

  override func closePrivateWindowID(
    _ windowID: String, contextID: String,
    completion: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    completion(true)
  }

  @MainActor private(set) var cancelledDownloadContexts: [String] = []

  override func cancelDownloads(inPrivateContextID contextID: String) {
    cancelledDownloadContexts.append(contextID)
  }

  override func releasePrivateContextID(_ contextID: String) -> Bool { true }
}
