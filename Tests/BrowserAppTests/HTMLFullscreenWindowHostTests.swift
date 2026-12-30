// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Testing
import WebKit

@testable import ArcusisBrowser

/// What the browser host does while a page is in its own fullscreen window (#4094).
@Suite @MainActor
struct HTMLFullscreenWindowHostTests {
  @Test func pageGetsAnEngineWindowThatIsNotABrowserWindow() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try await fixture.enterFullscreen()
    #expect(fixture.runtime.windows.count == 2)
    #expect(fixture.host.contexts.count == 1)
    #expect(fixture.host.workspace.workspace.windows.count == 1)
    #expect(fixture.context.pageWindows.isObserving)
    // Commands go to the browser window behind the page.
    #expect(fixture.key === fixture.pageWindow)
    #expect(fixture.host.activeContext === fixture.context)
  }

  @Test(arguments: [BrowserMenuCommand.closeTab, .closeWindow])
  func closeCommandsEndTheFullscreenOnly(command: BrowserMenuCommand) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try await fixture.enterFullscreen()
    fixture.host.perform(command)
    #expect(!fixture.store.isHTMLFullscreen)
    #expect(fixture.store.session.selectedPage?.tab.id == fixture.tab)
    try await fixture.finishExit()
    #expect(fixture.store.session.selectedPage?.tab.id == fixture.tab)
    #expect(fixture.host.contexts.count == 1)
    #expect(fixture.runtime.windows.count == 1)
    #expect(!fixture.context.pageWindows.isObserving)
  }

  @Test func addressCommandRunsOnceThePageIsBack() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try await fixture.enterFullscreen()
    fixture.host.perform(.newTab)
    #expect(!fixture.store.isHTMLFullscreen)
    #expect(!fixture.store.commandIsOpen)
    try await fixture.finishExit()
    #expect(fixture.store.commandIsOpen)
  }

  /// The page's window has the keyboard until the page is back.
  @Test func whatIsTypedOnTheWayOutGoesToTheAddressField() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try await fixture.enterFullscreen()
    let own = try #require(fixture.pageWindow)
    let browser = fixture.context.window
    fixture.store.earlyKeys.send = { key in
      if !fixture.takesKey(key) { browser.sendEvent(key) }
    }
    fixture.host.perform(.newTab)
    for letter in "heron" {
      #expect(fixture.takesKey(try keyDown(String(letter), keyCode: 0, [], in: own)))
    }
    try await fixture.finishExit()
    #expect(
      await eventually(within: .seconds(5)) {
        browser.contentView?.layoutSubtreeIfNeeded()
        return fixture.store.commandQuery == "heron"
      })
  }

  @Test func swipeToTheBrowserWindowNeverFloatsTheVideo() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    fixture.playVideo()
    try await fixture.enterFullscreen()
    let own = try #require(fixture.pageWindow)
    let browser = try #require(fixture.context.window as? OnScreenWindowDouble)

    // The Space changes first, and macOS draws the browser window later.
    browser.drawn = false
    fixture.leave(own)
    fixture.context.engine.spaceOrActivationChanged()
    await mainQueueTurns()
    fixture.context.engine.handOffPictureInPicture()
    #expect(fixture.runtime.floated.isEmpty)
    #expect(fixture.store.isHTMLFullscreen)

    browser.drawn = true
    browser.makeKeyAndOrderFront(nil)
    fixture.context.engine.handOffPictureInPicture()
    browser.report(NSWindow.didBecomeKeyNotification)
    await mainQueueTurns()
    #expect(fixture.pageWindow == nil)
    #expect(!fixture.store.isHTMLFullscreen)
    #expect(fixture.runtime.floated.isEmpty)
    #expect(fixture.context.engine.windowPresence.isOnScreen)
  }

  /// On the return the page's window loses the keyboard before the browser window has it. The page's
  /// window is still in front then, as if the user had turned to it from the browser window.
  @Test(arguments: WayOut.allCases)
  func leavingFullscreenNeverFloatsTheVideo(way: WayOut) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    fixture.playVideo()
    try await fixture.enterFullscreen()
    let own = try #require(fixture.pageWindow)
    let browser = try #require(fixture.context.window as? OnScreenWindowDouble)
    var returns = 0
    browser.beforeKey = {
      returns += 1
      own.loseKeyboard()
    }
    fixture.take(way)
    try await fixture.finishExit()
    #expect(returns == 1)
    #expect(fixture.runtime.floated.isEmpty)
    #expect(fixture.context.engine.windowPresence.isOnScreen)

    // A real departure afterwards still floats the video.
    browser.beforeKey = nil
    browser.loseKeyboard()
    #expect(fixture.runtime.floated == [fixture.tab.uuidString])
  }

  @Test func swipeToAnotherAppFloatsTheVideoOnce() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    fixture.playVideo()
    try await fixture.enterFullscreen()
    let own = try #require(fixture.pageWindow)
    let browser = try #require(fixture.context.window as? OnScreenWindowDouble)
    browser.elsewhere = true
    browser.drawn = false
    fixture.leave(own)
    fixture.context.engine.spaceOrActivationChanged()
    own.report(NSWindow.didChangeOcclusionStateNotification)
    await mainQueueTurns()
    fixture.context.engine.handOffPictureInPicture()
    #expect(fixture.runtime.floated == [fixture.tab.uuidString])
  }

  @Test(arguments: [BrowserMenuCommand.closeTab, .closeWindow, .fullScreen])
  func miniWindowGetsItsPageBack(command: BrowserMenuCommand) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let mini = try fixture.openMiniWindow()
    let tab = try #require(mini.store.session.selectedPage?.tab.id)
    #expect(!fixture.host.canPerform(command))
    mini.store.receiveHTMLFullscreen(tab, active: true)
    await mainQueueTurns()
    let own = try #require(mini.htmlFullscreen.pageWindow as? OnScreenWindowDouble)
    own.finishEntry()
    await mainQueueTurns()
    #expect(mini.store.htmlFullscreenPresented)
    #expect(!mini.store.htmlFullscreenFillsWindow)
    #expect(mini.store.pageWindowTabID == tab)
    // The key window is the page's own one, and commands go to the Mini window behind it.
    #expect(fixture.key === own)
    #expect(fixture.host.activeMiniWindow === mini)
    #expect(!fixture.host.canPerform(.reload))

    #expect(fixture.host.canPerform(command))
    fixture.host.perform(command)
    #expect(!mini.store.isHTMLFullscreen)
    await mainQueueTurns()
    own.finishExit()
    await mainQueueTurns()
    #expect(mini.htmlFullscreen.pageWindow == nil)
    #expect(mini.store.session.selectedPage?.tab.id == tab)
    #expect(fixture.host.miniWindows.count == 1)
    #expect(!mini.pageWindows.isObserving)
    // Nothing of this touches the regular window.
    #expect(fixture.context.htmlFullscreen.pageWindow == nil)
  }

  @Test func closingAMiniWindowClosesThePagesWindowToo() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let mini = try fixture.openMiniWindow()
    let tab = try #require(mini.store.session.selectedPage?.tab.id)
    mini.store.receiveHTMLFullscreen(tab, active: true)
    await mainQueueTurns()
    try #require(mini.htmlFullscreen.pageWindow as? OnScreenWindowDouble).finishEntry()
    #expect(fixture.runtime.windows.count == 3)
    mini.window.close()
    #expect(!mini.store.isHTMLFullscreen)
    #expect(mini.htmlFullscreen.pageWindow == nil)
    #expect(fixture.runtime.windows.count == 2)
  }

  /// The page can ask again before the exit has begun, and at every step of it.
  @Test func commandRunsOnceAlthoughThePageAsksAgainAtOnce() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try await fixture.enterFullscreen()
    let own = try #require(fixture.pageWindow)
    let sidebar = fixture.store.sidebarIsVisible
    func askAgain() async {
      for _ in 0..<5 { fixture.store.receiveHTMLFullscreen(fixture.tab, active: true) }
      await mainQueueTurns()
    }

    // Twice would show the sidebar as it was.
    fixture.host.perform(.sidebar)
    await askAgain()
    #expect(!fixture.store.isHTMLFullscreen)
    #expect(own.toggles == 2)
    #expect(fixture.store.sidebarIsVisible == sidebar)
    await askAgain()
    own.finishExit()
    await askAgain()
    #expect(fixture.store.sidebarIsVisible != sidebar)

    // The command is done, so the page may have a new window. That does not run it again.
    fixture.store.exitHTMLFullscreen()
    await mainQueueTurns()
    fixture.pageWindow?.finishEntry()
    await mainQueueTurns()
    fixture.pageWindow?.finishExit()
    await mainQueueTurns()
    #expect(fixture.pageWindow == nil)
    #expect(fixture.store.sidebarIsVisible != sidebar)
  }

  @Test func pageCommandsKeepTheFullscreen() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    try await fixture.enterFullscreen()
    fixture.host.perform(.reload)
    #expect(fixture.store.isHTMLFullscreen)
    fixture.host.perform(.fullScreen)
    #expect(!fixture.store.isHTMLFullscreen)
  }

  /// WebKit has a window of its own for a page in fullscreen, and Shaar's commands have to reach the
  /// browser window behind it.
  @Test(arguments: [BrowserMenuCommand.newTab, .search])
  func addressCommandLeavesWebKitFullscreenFirst(command: BrowserMenuCommand) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitFullscreen()
    #expect(fixture.host.activeContext === fixture.context)
    let webKitWindow = try #require(view.window as? OnScreenWindowDouble)
    fixture.host.perform(command)
    try await waitUntil("The page leaves as with Escape") { webKitWindow.escapes == 1 }
    #expect(view.requests == 0, "WebKit would report the end before the view is back")
    #expect(!fixture.store.commandIsOpen)
    view.move(to: .notInFullscreen)
    try await waitUntil("The address field opens") { fixture.store.commandIsOpen }
    #expect(fixture.key === fixture.context.window)
  }

  /// The browser window still has the keyboard while the page enters fullscreen, or no window has it.
  @Test(arguments: [true, false])
  func secondCloseTabWhileThePageEntersClosesNoOtherTab(browserHasKeyboard: Bool) async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let opened = fixture.store.session.open(URL(string: "https://localhost:3000/next")!)
    let next = try #require(opened)
    fixture.store.perform(.tab(space: fixture.store.session.selectedSpaceID, tab: fixture.tab))
    let view = try fixture.showWebKitFullscreen(.enteringFullscreen)
    for window in fixture.runtime.windows.values { window.key = false }
    (fixture.context.window as? OnScreenWindowDouble)?.key = browserHasKeyboard
    #expect(fixture.host.activeContext === fixture.context)
    fixture.host.perform(.closeTab)
    #expect(fixture.store.session.page(forTabID: fixture.tab) == nil)
    fixture.host.perform(.closeTab)
    #expect(fixture.store.session.page(forTabID: next) != nil)
    view.move(to: .inFullscreen)
    try await waitUntil("The page asks to leave fullscreen") { view.requests == 1 }
  }

  /// AppKit drops keys before it asks event monitors while WebKit's window goes into fullscreen.
  @Test func aKeyWhileThePageEntersIsHandledBeforeAppKitCanDropIt() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let opened = fixture.store.session.open(URL(string: "https://localhost:3000/next")!)
    let next = try #require(opened)
    fixture.store.perform(.tab(space: fixture.store.session.selectedSpaceID, tab: fixture.tab))
    let view = try fixture.showWebKitFullscreen(.enteringFullscreen)
    (fixture.context.window as? OnScreenWindowDouble)?.key = false
    var leftToAppKit = 0
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { _ in
      leftToAppKit += 1
      return nil
    }
    defer { monitor.map(NSEvent.removeMonitor) }

    NSApp.sendEvent(try closeTabKey())
    #expect(leftToAppKit == 0)
    #expect(fixture.store.session.page(forTabID: fixture.tab) == nil)
    view.move(to: .inFullscreen)
    try await waitUntil("The page asks to leave fullscreen") { view.requests == 1 }
    #expect(fixture.store.session.page(forTabID: next) != nil)
  }

  @Test func aKeyOutsideFullscreenGoesToAppKit() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    _ = try fixture.showWebKitFullscreen(.notInFullscreen)
    #expect(!fixture.host.routeFullscreenShortcut(try closeTabKey()))
    #expect(fixture.store.session.page(forTabID: fixture.tab) != nil)
  }

  /// The tab switcher waits for the release of Control, which AppKit could drop.
  @Test func controlTabWhileThePageEntersGoesToAppKit() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    _ = try fixture.showWebKitFullscreen(.enteringFullscreen)
    #expect(!fixture.host.routeFullscreenShortcut(try keyDown("\t", keyCode: 48, .control)))
  }

  private func closeTabKey() throws -> NSEvent { try keyDown("w", keyCode: 13, .command) }

  private func keyDown(
    _ key: String, keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow? = nil
  ) throws -> NSEvent {
    try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: window?.windowNumber ?? 0, context: nil, characters: key,
        charactersIgnoringModifiers: key,
        isARepeat: false, keyCode: keyCode))
  }

  @Test func webKitFullscreenEndsWithItsOwnCommand() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitFullscreen()
    fixture.host.perform(.zoomIn)
    let webKitWindow = try #require(view.window as? OnScreenWindowDouble)
    fixture.host.perform(.fullScreen)
    try await waitUntil("The page leaves as with Escape") { webKitWindow.escapes == 1 }
    view.move(to: .notInFullscreen)
    try await waitUntil("The browser window has the keyboard") {
      fixture.key === fixture.context.window
    }
    #expect((fixture.context.window as? OnScreenWindowDouble)?.toggles == 0)
    #expect(fixture.context.engine.webKitTabs.page(fixture.tab) != nil)
  }

  @Test func closeTabClosesATabInWebKitFullscreen() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitFullscreen()
    fixture.host.perform(.closeTab)
    #expect(fixture.context.engine.webKitTabs.page(fixture.tab) == nil)
    try await waitUntil("The page asks to leave fullscreen") { view.requests == 1 }
    #expect(view.emptied == 0)
    view.move(to: .notInFullscreen)
    try await waitUntil("The page ends") { view.emptied == 1 }
  }

  @Test func closeTabClosesThePageInFullscreenAndNotTheTabInFront() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let view = try fixture.showWebKitFullscreen()
    let opened = fixture.store.session.open(URL(string: "https://localhost:3000/next")!)
    let next = try #require(opened)
    #expect(fixture.store.session.selectedPage?.tab.id == next)
    fixture.host.perform(.closeTab)
    #expect(fixture.store.session.page(forTabID: next) != nil)
    #expect(fixture.store.session.page(forTabID: fixture.tab) == nil)
    try await waitUntil("The page asks to leave fullscreen") { view.requests == 1 }
  }
}

enum WayOut: CaseIterable {
  case page, escape, closeTab, closeWindow, fullScreen, greenButton
}

@MainActor
private final class Fixture {
  let root = FileManager.default.temporaryDirectory.appending(path: "page-window-\(UUID())")
  let runtime = PageWindowRuntime()
  let host: NativeBrowserHost
  let context: NativeBrowserContext
  let tab: UUID
  private let menu: NSMenu?
  var store: BrowserStore { context.store }
  var pageWindow: OnScreenWindowDouble? {
    context.htmlFullscreen.pageWindow as? OnScreenWindowDouble
  }
  var key: NSWindow? { runtime.keyWindow }

  init() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var session = BrowserSession.fresh()
    _ = session.open(URL(string: "https://localhost:3000/page")!)
    let file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "session.json"))
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime),
      workspace: try BrowserWorkspaceStore(file: file, initialSession: session),
      presentation: .hiddenProbe, usesPrimaryWindow: false,
      keyWindow: { [runtime] in runtime.keyWindow })
    try host.restore()
    menu = NSApp.mainMenu
    context = try #require(host.contexts.values.first)
    tab = try #require(context.store.session.selectedPage?.tab.id)
    // The hidden presentation does not bind fullscreen by itself.
    // The clock stands still, so a slow machine cannot run into a limit of the controller.
    let start = ContinuousClock.now
    context.htmlFullscreen = HTMLFullscreenWindowController(
      host: context.pageWindows.host, now: { start })
    context.htmlFullscreen.attach(to: context.window)
    context.store.bindHTMLFullscreen(context.htmlFullscreen)
    let window = try #require(context.window as? OnScreenWindowDouble)
    window.shown = true
    window.key = true
  }

  /// The tab's page as WebKit shows it in fullscreen, in a window that Shaar did not make.
  func showWebKitFullscreen(
    _ state: WKWebView.FullscreenState = .inFullscreen
  ) throws -> FullscreenView {
    let view = FullscreenView(state: state)
    let profile = try #require(store.session.profileID(forTabID: tab))
    let address = try #require(store.session.selectedPage?.tab.url)
    let page = WebKitPage(tabID: tab, profileID: profile, address: address, view: view)
    page.longestFullscreenExit = .seconds(600)
    context.engine.webKitTabs.add(page)
    try runtime.createWindowID("webkit")
    let window = try #require(runtime.windows["webkit"])
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    return view
  }

  /// The hosts of other tests put their own menu in place of this one.
  func takesKey(_ event: NSEvent) -> Bool {
    let other = NSApp.mainMenu
    NSApp.mainMenu = menu
    defer { NSApp.mainMenu = other }
    return host.takesKey(event)
  }

  func openMiniWindow() throws -> MiniBrowserController {
    host.perform(.newMiniWindow)
    let mini = try #require(host.miniWindows.values.first)
    mini.store.perform(.open(URL(string: "https://localhost:3000/mini")!))
    let start = ContinuousClock.now
    mini.presentFullscreen(
      with: HTMLFullscreenWindowController(host: mini.pageWindows.host, now: { start }))
    let window = try #require(mini.window as? OnScreenWindowDouble)
    (context.window as? OnScreenWindowDouble)?.key = false
    window.makeKeyAndOrderFront(nil)
    return mini
  }

  func enterFullscreen() async throws {
    store.receiveHTMLFullscreen(tab, active: true)
    await mainQueueTurns()
    let window = try #require(pageWindow)
    (context.window as? OnScreenWindowDouble)?.key = false
    window.finishEntry()
    await mainQueueTurns()
    #expect(store.htmlFullscreenPresented)
  }

  func playVideo() {
    context.engine.liveTabs.insert(tab)
    context.engine.windowReport = { window in
      guard let window else { return WindowReport(isOrderedIn: false) }
      return WindowReport(
        isKey: window.isKeyWindow, isDrawn: window.occlusionState.contains(.visible),
        isOnActiveSpace: window.isOnActiveSpace)
    }
    store.media.update(
      tab, state: MediaSessionState(playbackState: .playing, actions: [.pause], hasVideo: true))
    context.engine.handOffPictureInPicture()
  }

  /// The Space of the page's window is not in front any more.
  func leave(_ window: OnScreenWindowDouble) {
    window.key = false
    window.drawn = false
    window.elsewhere = true
  }

  func take(_ way: WayOut) {
    switch way {
    case .page: store.receiveHTMLFullscreen(tab, active: false)
    case .escape: store.exitHTMLFullscreen()
    case .closeTab: host.perform(.closeTab)
    case .closeWindow: host.perform(.closeWindow)
    case .fullScreen: host.perform(.fullScreen)
    // macOS starts the exit by itself.
    case .greenButton: break
    }
  }

  func finishExit() async throws {
    await mainQueueTurns()
    try #require(pageWindow).finishExit()
    await mainQueueTurns()
    #expect(pageWindow == nil)
  }

  func cleanUp() {
    // An open panel in a window that claims to be key would take the focus from other suites.
    store.dismissCommand()
    host.detach()
    // Also the closed ones: they still claim to be key, and may hold a text field.
    for window in runtime.created {
      window.key = false
      window.shown = false
      window.contentView = nil
      window.close()
    }
    try? FileManager.default.removeItem(at: root)
  }
}

class PageWindowRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: OnScreenWindowDouble] = [:]
  /// Every window of the test, also after the app has closed it.
  private(set) var created: [OnScreenWindowDouble] = []
  private(set) var floated: [String] = []
  private(set) var exitedPictureInPicture: [String] = []
  var tabWindowIDs: [String: String] = [:]
  var deferPictureInPictureReply = false
  private(set) var pictureInPictureReplies: [(Bool) -> Void] = []
  private var views: [String: NSView] = [:]

  /// The newest window that the app made key.
  @MainActor var keyWindow: NSWindow? {
    windows.values.filter(\.key).max { $0.keyOrder < $1.keyOrder }
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }

  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = OnScreenWindowDouble(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.key = false
      windows[windowID] = window
      created.append(window)
    }
  }

  override func closeWindowID(_ windowID: String) -> Bool {
    MainActor.assumeIsolated {
      guard let window = windows.removeValue(forKey: windowID) else { return false }
      window.close()
      return true
    }
  }

  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }

  override func windowID(forTabID tabID: String) -> String? { tabWindowIDs[tabID] }

  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }

  override func enterPictureInPicture(
    inTabID tabID: String, completion: @escaping (Bool) -> Void
  ) {
    floated.append(tabID)
    if deferPictureInPictureReply {
      pictureInPictureReplies.append(completion)
    } else {
      completion(true)
    }
  }

  override func exitPictureInPicture(inTabID tabID: String) {
    exitedPictureInPicture.append(tabID)
  }

  override func view(forTabID tabID: String) -> NSView? {
    MainActor.assumeIsolated {
      let view = views[tabID] ?? NSView()
      views[tabID] = view
      return view
    }
  }
}
