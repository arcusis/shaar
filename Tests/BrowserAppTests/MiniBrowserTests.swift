// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import SwiftUI
import Testing
import XCTest

@testable import ArcusisBrowser

@Suite @MainActor
struct MiniBrowserTests {
  @Test func closingNormalAndMiniWindowsDetachesTheirHostedContent() async throws {
    let runtime = MiniWindowCreationRuntime()
    runtime.providesWindows = true
    let events = BrowserRuntimeEvents(runtime: runtime)
    let host = NativeBrowserHost(
      events: events, workspace: try BrowserWorkspaceStore(), presentation: .hiddenProbe,
      usesPrimaryWindow: false)
    defer {
      host.detach()
      for window in runtime.windows.values { window.close() }
    }
    try host.restore()
    weak var mainStore: BrowserStore?
    weak var miniStore: BrowserStore?
    weak var mainEngine: BrowserEngine?
    weak var miniEngine: BrowserEngine?
    try autoreleasepool {
      let main = try #require(host.contexts.values.first)
      let mini = try MiniBrowserController(
        events: events, target: main.store, targetWindow: main.window, url: nil,
        presentsWindow: false)
      mainStore = main.store
      mainEngine = main.engine
      miniStore = mini.store
      miniEngine = mini.engine
      let miniContent = try #require(mini.window.contentView)
      let hosted = try #require(miniContent.subviews.first)
      events.windowClosed(mini.engine.windowID, quitting: false)
      #expect(hosted.superview == nil)
      #expect(mini.store.engine == nil && mini.store.storeWithMoreTabs == nil)
      #expect(mini.store.onSessionChanged == nil && mini.store.onCloseTab == nil)
      #expect(main.store.engine === main.engine)

      events.windowClosed(main.nativeID, quitting: false)
      #expect(main.hosting.rootView == nil && main.hosting.superview == nil)
      #expect(main.store.engine == nil && main.store.onSessionChanged == nil)
      #expect(main.store.onNavigatePage == nil && main.store.onFindRequest == nil)
      #expect(main.store.historyCommands == nil && main.store.launcherActions == nil)
      #expect(host.contexts.isEmpty)
    }
    // The runtime deliberately keeps both NSWindows alive.
    #expect(await eventually { mainEngine == nil && miniEngine == nil })
    #expect(await eventually { mainStore == nil && miniStore == nil })
  }

  @Test func nativeFullscreenMenuExitsOnlyTheActiveMiniWindow() throws {
    let runtime = MiniWindowCreationRuntime()
    runtime.providesWindows = true
    var key: NSWindow?
    let host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { key })
    defer {
      host.detach()
      for window in runtime.windows.values { window.close() }
    }
    try host.restore()
    let main = try #require(host.contexts.values.first)
    main.store.perform(.open(URL(string: "https://main.example")!))
    let mainTab = try #require(main.store.session.selectedPage?.tab.id)
    main.store.receiveHTMLFullscreen(mainTab, active: true)
    host.perform(.newMiniWindow)
    key = runtime.createdIDs.last.flatMap { runtime.windows[$0] }
    let mini = try #require(host.activeMiniWindow)
    #expect(!mini.window.isVisible)
    mini.store.perform(.open(URL(string: "https://mini.example")!))
    let tab = try #require(mini.store.session.selectedPage?.tab.id)
    let menu = NativeBrowserHost.makeMenu(target: host)
    let item = try #require(
      menu.items.compactMap(\.submenu).flatMap(\.items).first {
        $0.representedObject as? String == BrowserMenuCommand.fullScreen.rawValue
      })
    #expect(!host.validateMenuItem(item))
    mini.store.receiveHTMLFullscreen(tab, active: true)
    #expect(host.validateMenuItem(item))
    #expect(item.title == ShellL10n.string("Exit Full Screen"))
    host.perform(.fullScreen)
    #expect(!mini.store.isHTMLFullscreen)
    #expect(!host.validateMenuItem(item))
    #expect(main.store.htmlFullscreenTabID == mainTab)
  }

  @Test func miniWindowsFollowTheCardAndAddressSetting() throws {
    let settings = try TemporaryDefaults()
    defer { settings.remove() }
    let defaults = settings.defaults
    let runtime = MiniWindowCreationRuntime()
    runtime.providesWindows = true
    let targetWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 520), styleMask: [.borderless],
      backing: .buffered, defer: false)
    targetWindow.isReleasedWhenClosed = false
    defer {
      targetWindow.close()
      for window in runtime.windows.values { window.close() }
    }

    let mini = try MiniBrowserController(
      events: BrowserRuntimeEvents(runtime: runtime), target: BrowserStore(),
      targetWindow: targetWindow, url: nil, presentsWindow: false,
      savePromptKinds: { SavePromptPreferences.browserWindowKinds(defaults: defaults) })

    #expect(mini.engine.savePromptKinds == [.card, .address])

    defaults.set(false, forKey: SavePromptPreferences.cardsAndAddressesKey)
    #expect(mini.engine.savePromptKinds.isEmpty)

    defaults.set(true, forKey: SavePromptPreferences.cardsAndAddressesKey)
    #expect(mini.engine.savePromptKinds == [.card, .address])
  }

  @Test func miniWindowObservesPresenceUntilClosed() throws {
    let runtime = MiniWindowCreationRuntime()
    runtime.providesWindows = true
    let events = BrowserRuntimeEvents(runtime: runtime)
    let targetWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 520), styleMask: [.borderless],
      backing: .buffered, defer: false)
    targetWindow.isReleasedWhenClosed = false
    defer {
      targetWindow.close()
      for window in runtime.windows.values { window.close() }
    }

    let mini = try MiniBrowserController(
      events: events, target: BrowserStore(), targetWindow: targetWindow, url: nil,
      presentsWindow: false)
    var reports = 0
    mini.engine.windowReport = { _ in
      reports += 1
      return WindowReport()
    }

    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: mini.window)
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared)
    #expect(reports == 2)

    events.windowClosed(mini.engine.windowID, quitting: false)
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: mini.window)
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared)
    #expect(reports == 2, "observers stop delivering notifications after window close")
  }

  @Test func miniFullscreenExitOnlyDismissesItsOwnTab() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://mini.example")!))
    let first = try #require(store.session.selectedPage?.tab.id)
    #expect(MiniBrowserWindow.fullscreenExit(in: store, hasAttachedSheet: false) == nil)
    store.receiveHTMLFullscreen(first, active: true)
    #expect(MiniBrowserWindow.fullscreenExit(in: store, hasAttachedSheet: true) == nil)
    let staleExit = try #require(
      MiniBrowserWindow.fullscreenExit(in: store, hasAttachedSheet: false))
    store.receiveHTMLFullscreen(first, active: false)
    store.perform(.open(URL(string: "https://next.example")!))
    let next = try #require(store.session.selectedPage?.tab.id)
    store.receiveHTMLFullscreen(next, active: true)
    staleExit()
    #expect(store.htmlFullscreenTabID == next)
    let exit = try #require(MiniBrowserWindow.fullscreenExit(in: store, hasAttachedSheet: false))
    exit()
    #expect(!store.isHTMLFullscreen)
  }

  @Test(arguments: [JavaScriptDialogKind.confirm, .beforeUnload])
  func miniFullscreenDialogOwnsEscapeUntilDismissed(kind: JavaScriptDialogKind) throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://mini.example/player")!))
    let space = store.session.selectedSpace
    let tab = try #require(space.selectedTab)
    let mini = MiniBrowserWindow(
      store: store, engine: nil, destinations: [space], destination: space.id,
      onNavigate: { _ in }, onDestination: { _ in true }, onOpen: {})
    let request = try #require(
      JavaScriptDialogRequest(payload: [
        "schemaVersion": 1, "id": "mini-dialog", "profileID": space.profileID.uuidString,
        "tabID": tab.id.uuidString, "pageURL": tab.url.absoluteString,
        "origin": "https://mini.example", "dialogType": kind.rawValue,
        "message": "Leave this page?", "defaultPrompt": "",
      ]))
    var replies: [Bool] = []
    store.onJavaScriptDialogDecision = { _, accepted, _ in replies.append(accepted) }
    store.receiveHTMLFullscreen(tab.id, active: true)
    let exit = try #require(MiniBrowserWindow.fullscreenExit(in: store, hasAttachedSheet: false))
    #expect(store.requestJavaScriptDialog(request))
    #expect(mini.sheets.selection.wrappedValue?.id == request.sheetID)
    #expect(MiniBrowserWindow.fullscreenExit(in: store, hasAttachedSheet: false) == nil)
    exit()
    #expect(store.isHTMLFullscreen)
    mini.sheets.selection.wrappedValue = nil
    store.sheetDidDismiss()
    #expect(replies == [false])
    #expect(store.sheet == nil)
    #expect(MiniBrowserWindow.fullscreenExit(in: store, hasAttachedSheet: false) != nil)
    store.sheet = .downloads(profileID: space.profileID)
    #expect(mini.sheets.selection.wrappedValue == nil)
  }

  @Test func siteFullscreenTemporarilyRemovesMiniToolbar() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://mini.example")!))
    let tab = try #require(store.session.selectedPage?.tab.id)
    let space = store.session.selectedSpace
    @MainActor func height() -> CGFloat {
      let view = MiniBrowserWindow(
        store: store, engine: nil, destinations: [space], destination: space.id,
        onNavigate: { _ in }, onDestination: { _ in true }, onOpen: {})
      return NSHostingView(rootView: view.frame(width: 680)).fittingSize.height
    }
    let original = height()
    store.receiveHTMLFullscreen(tab, active: true)
    #expect(height() < original)
    store.exitHTMLFullscreen()
    #expect(height() == original)
    #expect(store.session.selectedPage?.tab.id == tab)
  }

  @Test func rejectedProfileSwitchKeepsMiniDestination() {
    let current = UUID()
    let requested = UUID()
    var selection = MiniDestinationSelection(id: current)
    var routed: UUID?
    selection.select(requested) { id in
      routed = id
      return false
    }
    #expect(routed == requested)
    #expect(selection.id == current)
    selection.select(requested) { _ in true }
    #expect(selection.id == requested)
  }

  @Test func externalURLRoutingHonorsPreferenceAndRejectsOtherSchemes() {
    let url = URL(string: "https://example.com")!
    #expect(MiniLinkRoute.route(url, inMainWindow: false) == .mini(url))
    #expect(MiniLinkRoute.route(url, inMainWindow: true) == .main(url))
    #expect(MiniLinkRoute.route(URL(string: "file:///tmp/a")!, inMainWindow: false) == nil)
  }

  @Test func moveAndArchivePreserveSpaceAndProfile() throws {
    let store = BrowserStore()
    let space = store.session.selectedSpace
    let tab = BrowserTab(url: URL(string: "https://example.com/path")!, title: "Example")
    #expect(store.receiveMiniTab(tab, in: space.id, profileID: UUID(), archive: false) == false)
    #expect(store.receiveMiniTab(tab, in: space.id, profileID: space.profileID, archive: false))
    #expect(store.session.selectedSpace.selectedTab?.title == "Example")
    #expect(store.receiveMiniTab(tab, in: space.id, profileID: space.profileID, archive: true))
    #expect(store.session.recentlyClosedTabs(in: space.id).first?.tab.url == tab.url)
  }

  @Test func archivingMiniTabDoesNotChangeMainWindowSelection() throws {
    var session = BrowserSession.fresh()
    let first = session.open(URL(string: "https://first.example")!)!
    _ = session.open(URL(string: "https://second.example")!)
    let spaceID = session.selectedSpaceID
    session.selectTab(first, in: spaceID)
    let store = BrowserStore(session: session)
    let miniTab = BrowserTab(url: URL(string: "https://mini.example")!)

    #expect(
      store.receiveMiniTab(
        miniTab, in: spaceID, profileID: session.selectedSpace.profileID, archive: true))
    #expect(store.session.selectedSpace.selectedTabID == first)
    #expect(store.session.recentlyClosedTabs(in: spaceID).first?.tab.url == miniTab.url)
  }

  @Test func archivingMiniTabKeepsSelectedFavorite() throws {
    var session = BrowserSession.fresh()
    let spaceID = session.selectedSpaceID
    let profileID = session.selectedSpace.profileID
    _ = session.open(URL(string: "https://ordinary.example")!)
    let favoriteID = session.addFavorite(
      profileID: profileID, originalURL: URL(string: "https://favorite.example")!)!
    let selected = session.selectFavorite(favoriteID, in: spaceID)
    #expect(selected)
    let store = BrowserStore(session: session)

    #expect(
      store.receiveMiniTab(
        BrowserTab(url: URL(string: "https://mini.example")!), in: spaceID,
        profileID: profileID, archive: true))
    #expect(store.session.selectedSpace.selectedFavoriteID == favoriteID)
  }

  @Test func failedMiniWindowCreationClosesNativeWindow() {
    let runtime = MiniWindowCreationRuntime()
    let target = BrowserStore()
    let targetWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 520), styleMask: [.borderless],
      backing: .buffered, defer: false)
    targetWindow.isReleasedWhenClosed = false
    defer { targetWindow.close() }

    #expect(throws: (any Error).self) {
      try MiniBrowserController(
        events: BrowserRuntimeEvents(runtime: runtime), target: target,
        targetWindow: targetWindow, url: nil)
    }
    #expect(runtime.createdIDs.count == 1)
    #expect(runtime.closedIDs == runtime.createdIDs)
  }
}

private final class MiniWindowCreationRuntime: ARCChromiumRuntime {
  var createdIDs: [String] = []
  var closedIDs: [String] = []
  var providesWindows = false
  var windows: [String: NSWindow] = [:]

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}
  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    let window = windows[windowID]
    return MainActor.assumeIsolated { window?.contentView }
  }

  override func createWindowID(_ windowID: String) throws {
    createdIDs.append(windowID)
    guard providesWindows else { return }
    windows[windowID] = MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      return window
    }
  }

  override func closeWindowID(_ windowID: String) -> Bool {
    closedIDs.append(windowID)
    return true
  }
}

@MainActor final class MiniBrowserVisualTests: XCTestCase {
  func testCapture() throws {
    try XCTSkipUnless(SidebarVisualCaptureSupport.enabled, "Visual capture requires opt-in")
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let store = BrowserStore()
    let space = store.session.selectedSpace
    store.perform(.open(URL(string: "https://example.com")!))
    let view = MiniBrowserWindow(
      store: store, engine: nil, destinations: [space],
      destination: space.id, onNavigate: { _ in }, onDestination: { _ in true }, onOpen: {})
    let host = NSHostingView(rootView: view.frame(width: 680, height: 520))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    let _ = try VisualCapture.render(host, to: URL(fileURLWithPath: "/tmp/mini-browser.png"))
    window.close()
  }
}
