// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

/// Which browser window a picture-in-picture window belongs to, and who gets its keyboard (#3986).
@Suite @MainActor
struct FloatingPageWindowsTests {
  private let first = TestWindow()
  private let second = TestWindow()
  private let floating = NativeWidgetMacTestWindow()
  private let notifications = NotificationCenter()

  private func pages(
    _ titles: (Set<String>, Set<String>) = (["First"], ["Second"]), video: NSWindow? = nil
  ) -> FloatingPageWindows {
    let owners = [
      FloatingPageWindows.Owner(window: first, hasPageTitle: titles.0.contains),
      FloatingPageWindows.Owner(window: second, hasPageTitle: titles.1.contains, video: video),
    ]
    return FloatingPageWindows(
      owners: { owners }, notifications: notifications, isAppActive: { false })
  }

  private func event(
    _ type: NSEvent.EventType, in window: NSWindow, at time: TimeInterval = 100
  ) -> WindowEvent {
    WindowEvent(type, in: window, at: time)
  }

  @Test func aClickInTheFloatingWindowCountsWhileItIsHandled() {
    func isInUse(_ event: NSEvent?, at now: TimeInterval = 100.2) -> Bool {
      FloatingPageWindows.isInUse(event: event, keyWindow: nil, now: now)
    }
    #expect(isInUse(event(.leftMouseUp, in: floating)))
    #expect(isInUse(event(.keyDown, in: floating)))
    #expect(!isInUse(event(.leftMouseUp, in: floating), at: 104))
    #expect(!isInUse(event(.mouseMoved, in: floating)))
    #expect(!isInUse(event(.leftMouseUp, in: first)))
    #expect(!isInUse(nil))
  }

  @Test func theFloatingWindowWithTheKeyboardIsInUse() {
    #expect(FloatingPageWindows.isInUse(event: nil, keyWindow: floating, now: 0))
    #expect(!FloatingPageWindows.isInUse(event: nil, keyWindow: first, now: 0))
  }

  @Test func keyChangesAndKnownVideosNeverReadTabTitles() {
    let pages = FloatingPageWindows(
      owners: {
        [
          .init(
            window: first,
            hasPageTitle: { _ in
              Issue.record("Unexpected tab title scan")
              return false
            }, video: floating)
        ]
      }, notifications: notifications)
    pages.start()
    defer { pages.stop() }
    becomeKey(first)
    #expect(pages.owner(of: floating) === first)
  }

  @Test func ordinaryWindowsTakeTheirOwnCommands() {
    let pages = pages()
    #expect(pages.commandWindow(for: first) === first)
    #expect(pages.floatingWindow(for: first) == nil)
    #expect(pages.commandWindow(for: nil) == nil)
    // Chromium's other windows and Shaar's own floating panels are not picture-in-picture.
    let bubble = NativeWidgetMacTestWindow()
    bubble.level = .normal
    #expect(pages.commandWindow(for: bubble) === bubble)
    let panel = TestWindow()
    panel.level = .floating
    panel.collectionBehavior = .canJoinAllSpaces
    #expect(pages.commandWindow(for: panel) === panel)
  }

  @Test func theWindowThatHadTheKeyboardOwnsTheFloatingWindow() {
    let pages = pages()
    pages.start()
    defer { pages.stop() }
    floating.title = "Picture in picture"
    becomeKey(first)
    becomeKey(floating)
    // Using another window later does not move the floating window to it.
    becomeKey(second)
    becomeKey(floating)
    #expect(pages.floatingWindow(for: floating) === floating)
    #expect(pages.commandWindow(for: floating) === first)
  }

  @Test func aWindowThatOpensWithoutTheKeyboardKeepsItsOpener() {
    let pages = pages()
    pages.start()
    defer { pages.stop() }
    becomeKey(first)
    post(NSWindow.didChangeOcclusionStateNotification, floating)
    becomeKey(second)
    becomeKey(floating)
    #expect(pages.commandWindow(for: floating) === first)
  }

  @Test func thePageTitleCorrectsTheOwnerAfterTheUserMovedOn() {
    let pages = pages()
    pages.start()
    defer { pages.stop() }
    floating.title = "First"
    becomeKey(second)
    becomeKey(floating)
    #expect(pages.commandWindow(for: floating) === first)
  }

  @Test func theOpenerDecidesBetweenWindowsWithTheSamePage() {
    let pages = pages((["Call"], ["Call"]))
    pages.start()
    defer { pages.stop() }
    floating.title = "Call"
    #expect(pages.commandWindow(for: floating) == nil)
    becomeKey(second)
    becomeKey(floating)
    #expect(pages.commandWindow(for: floating) === second)
  }

  @Test func theEngineNamesTheOwnerOfAFloatingVideo() {
    let pages = pages(video: floating)
    pages.start()
    defer { pages.stop() }
    becomeKey(first)
    becomeKey(floating)
    #expect(pages.commandWindow(for: floating) === second)
  }

  @Test func closedPrivateKeyWindowNeverFallsBackToEarlierRegularWindow() {
    let privateWindow = TestWindow()
    var currentOwners = [
      FloatingPageWindows.Owner(window: first, hasPageTitle: { $0 == "First" }),
      FloatingPageWindows.Owner(window: privateWindow, hasPageTitle: { $0 == "Private" }),
    ]
    let pages = FloatingPageWindows(
      owners: { currentOwners }, notifications: notifications, isAppActive: { false })
    pages.start()
    defer { pages.stop() }
    floating.title = "Picture in picture"
    becomeKey(first)
    becomeKey(privateWindow)
    currentOwners.removeLast()
    becomeKey(floating)
    #expect(pages.commandWindow(for: floating) == nil)
  }

  @Test(arguments: [
    KeyboardReturn(expected: true),
    KeyboardReturn(closes: false, expected: false),
    KeyboardReturn(appIsActive: false, expected: false),
    KeyboardReturn(ownerIsOnScreen: false, expected: false),
    KeyboardReturn(ownerIsInThisSpace: false, expected: false),
  ])
  func closingReturnsTheKeyboardOnlyInTheActiveApp(_ scenario: KeyboardReturn) async throws {
    let owner = FloatingPageWindows.Owner(window: first, hasPageTitle: { _ in false })
    var receivers: [NSWindow] = []
    let pages = FloatingPageWindows(
      owners: { [owner] }, notifications: notifications,
      isAppActive: { scenario.appIsActive },
      giveKeyboard: { receivers.append($0) })
    pages.start()
    defer { pages.stop() }
    first.onScreen = scenario.ownerIsOnScreen
    first.inThisSpace = scenario.ownerIsInThisSpace
    becomeKey(first)
    becomeKey(floating)
    floating.onScreen = !scenario.closes
    post(NSWindow.didResignKeyNotification, floating)
    if scenario.expected {
      #expect(await eventually { receivers == [first] })
    } else {
      try await Task.sleep(for: .milliseconds(200))
      #expect(receivers.isEmpty)
    }
  }

  private func becomeKey(_ window: NSWindow) { post(NSWindow.didBecomeKeyNotification, window) }

  private func post(_ name: Notification.Name, _ window: NSWindow) {
    notifications.post(name: name, object: window)
  }
}

struct KeyboardReturn: Sendable {
  var closes = true
  var appIsActive = true
  var ownerIsOnScreen = true
  var ownerIsInThisSpace = true
  let expected: Bool
}

/// Where the host sends a command while a picture-in-picture window has the keyboard.
@Suite @MainActor
struct FloatingWindowCommandTests {
  @Test func commandsReachTheBrowserWindowBehindTheFloatingOne() throws {
    let fixture = try FloatingCommandFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    fixture.keyWindow = fixture.floating
    // Without a known owner only commands of the app itself are allowed.
    #expect(!fixture.host.canPerform(.newTab))
    #expect(fixture.host.canPerform(.newWindow))

    fixture.floating.title = "Page"
    #expect(fixture.host.activeContext === context)
    for command in [BrowserMenuCommand.newTab, .search, .reload, .settings, .find, .sidebar] {
      #expect(fixture.host.canPerform(command), "\(command)")
    }
    fixture.host.perform(.search)
    #expect(context.store.commandIsOpen)
    #expect(context.store.commandQuery == "https://localhost:3000/page")
  }

  @Test(arguments: [BrowserMenuCommand.closeTab, .closeWindow])
  func closingActsOnTheFloatingWindowOnly(_ command: BrowserMenuCommand) throws {
    let fixture = try FloatingCommandFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    let tabs = context.store.session.selectedSpace.tabs.map(\.id)
    let item = NSMenuItem()
    item.representedObject = BrowserMenuCommand.closeTab.rawValue

    fixture.keyWindow = context.window
    _ = fixture.host.validateMenuItem(item)
    #expect(item.title == ShellL10n.string("Close tab"))

    // This holds even when the owner is not known.
    for title in ["", "Page"] {
      fixture.floating.title = title
      fixture.floating.closeCount = 0
      fixture.keyWindow = fixture.floating
      #expect(fixture.host.validateMenuItem(item))
      #expect(item.title == ShellL10n.string("Close window"))
      fixture.host.perform(command)
      #expect(fixture.floating.closeCount == 1)
      #expect(context.store.session.selectedSpace.tabs.map(\.id) == tabs)
      #expect(fixture.runtime.closedWindows.isEmpty)
    }
  }

  @Test func theFileMenuListsCloseWindowOnce() throws {
    let fixture = try FloatingCommandFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    let page = try #require(context.store.session.selectedPage?.tab.id)
    fixture.keyWindow = context.window
    let menu = NativeBrowserHost.makeMenu(target: fixture.host)
    let items = menu.items.compactMap(\.submenu).flatMap(\.items)
    func item(_ command: BrowserMenuCommand) -> NSMenuItem? {
      items.first { $0.representedObject as? String == command.rawValue }
    }
    let closeTab = try #require(item(.closeTab))
    let closeWindow = try #require(item(.closeWindow))

    #expect(fixture.host.validateMenuItem(closeTab))
    #expect(closeTab.title == ShellL10n.string("Close tab") && !closeWindow.isHidden)

    context.store.closeTab(page)
    #expect(context.store.session.selectedPage == nil)
    #expect(fixture.host.validateMenuItem(closeTab))
    #expect(closeTab.title == ShellL10n.string("Close window") && closeWindow.isHidden)
    // Its shortcut still closes the window.
    #expect(closeWindow.allowsKeyEquivalentWhenHidden)
    #expect(fixture.host.validateMenuItem(closeWindow))
  }

  @Test(arguments: [BrowserMenuCommand.closeTab, .closeWindow])
  func closingEndsTheWindowForConnectingAnAccount(_ command: BrowserMenuCommand) throws {
    let fixture = try FloatingCommandFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    let tabs = context.store.session.selectedSpace.tabs.map(\.id)
    fixture.host.presentNewProfile()
    let model = try #require(fixture.host.profileOnboarding?.model)
    defer { model.cancel() }
    model.name = "Work"
    model.continueToNext()
    model.connect(.google)
    let flow = try #require(fixture.host.accountSignIns.values.first)
    let popup = try #require(flow.requestedWindow(type: "popup", userGesture: true))

    fixture.keyWindow = fixture.runtime.windows[popup]
    #expect(fixture.host.canPerform(command))
    fixture.host.perform(command)
    #expect(fixture.runtime.closedWindows == [popup])
    #expect(fixture.host.accountSignIns.count == 1)

    fixture.keyWindow = flow.window
    #expect(fixture.host.canPerform(command) && !fixture.host.canPerform(.newTab))
    fixture.host.perform(command)
    #expect(fixture.host.accountSignIns.isEmpty)
    #expect(model.connecting == nil)
    #expect(context.store.session.selectedSpace.tabs.map(\.id) == tabs)
  }

  /// Neither has tabs, so the close shortcuts close the window itself.
  @Test(arguments: [BrowserMenuCommand.closeTab, .closeWindow])
  func closingEndsSetupAndNewProfile(_ command: BrowserMenuCommand) throws {
    let fixture = try FloatingCommandFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    fixture.host.presentNewProfile()
    fixture.keyWindow = try #require(fixture.host.profileOnboarding?.window)
    #expect(fixture.host.canPerform(command) && !fixture.host.canPerform(.newTab))
    fixture.host.perform(command)
    #expect(fixture.host.profileOnboarding == nil)

    let folder = try TemporaryFolder()
    defer { folder.remove() }
    let marker = try #require(try FirstRunState.pendingMarker(in: folder.url))
    let setup = FirstRunSetupWindow(
      model: FirstRunSetupModel(store: context.store, location: .installed), marker: marker)
    var closed = 0
    setup.onClose = { closed += 1 }
    fixture.host.firstRunSetup = setup
    fixture.keyWindow = setup.window
    #expect(fixture.host.canPerform(command) && !fixture.host.canPerform(.newTab))
    fixture.host.perform(command)
    #expect(closed == 1 && !FileManager.default.fileExists(atPath: marker.path))
  }

  @Test func aPrivateWindowKeepsTheCommandsOfItsFloatingWindow() throws {
    let fixture = try FloatingCommandFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    fixture.host.perform(.newPrivateWindow)
    let owner = try #require(fixture.host.privateWindowOwners.first)
    fixture.floating.title = owner.store.session.selectedSpace.tabs[0].title
    fixture.keyWindow = fixture.floating

    #expect(fixture.host.activeContext == nil)
    #expect(fixture.host.canPerform(.settings))
    #expect(!fixture.host.canPerform(.history))
    fixture.host.perform(.newTab)
    #expect(owner.store.commandIsOpen)
    #expect(!context.store.commandIsOpen)
  }

  @Test func aMiniWindowDoesNotPassCommandsToTheMainWindow() throws {
    let fixture = try FloatingCommandFixture()
    defer { fixture.cleanUp() }
    let context = try #require(fixture.host.contexts.values.first)
    fixture.keyWindow = context.window
    fixture.host.perform(.newMiniWindow)
    let mini = try #require(fixture.host.miniWindows.values.first)
    mini.navigate("https://localhost:3000/mini")
    fixture.floating.title = try #require(mini.store.session.selectedPage?.tab.title)
    fixture.keyWindow = fixture.floating

    #expect(fixture.host.activeMiniWindow === mini)
    #expect(!fixture.host.canPerform(.newTab))
    fixture.host.perform(.newTab)
    #expect(!context.store.commandIsOpen)
    fixture.host.perform(.closeTab)
    #expect(fixture.floating.closeCount == 1)
    #expect(fixture.host.miniWindows.count == 1)
  }
}

/// Settings opened while a private window has the keyboard (#4084).
@Suite @MainActor
struct PrivateWindowSettingsTests {
  @Test func commandCommaOpensSettingsWithNothingFromThePrivateWindow() throws {
    let fixture = try FloatingCommandFixture()
    defer { fixture.cleanUp() }
    let regular = try #require(fixture.host.contexts.values.first)
    let owner = try fixture.openPrivateWindow()
    let regularSession = regular.store.session
    let privateSession = owner.store.session
    let menu = NativeBrowserHost.makeMenu(target: fixture.host, channel: .developerID)

    #expect(ShortcutPageRouting.route(try commandComma(), menu: menu, responder: nil))

    let settings = try #require(fixture.host.settingsController)
    let window = try #require(settings.window)
    // The first profile stands in, whichever one the private window belongs to.
    #expect(settings.selectedProfileID == settings.profiles.first?.id)
    let profileID = regularSession.selectedSpace.profileID
    let siteAccess = settings.state.browserStoreForSiteAccess(
      profileID: profileID, keyWindow: owner.window)
    #expect(siteAccess !== owner.store)
    #expect(owner.store.session == privateSession)
    #expect(regular.store.session == regularSession)

    settings.selectProfile(profileID)
    fixture.host.perform(.settings)
    #expect(settings.window === window)
    #expect(settings.selectedProfileID == profileID)
  }

  @Test func launcherOfAPrivateWindowOpensSettings() throws {
    let fixture = try FloatingCommandFixture()
    defer { fixture.cleanUp() }
    let owner = try fixture.openPrivateWindow()
    let actions = try #require(owner.store.launcherActions)

    #expect(actions.available().contains { $0.id == BrowserMenuCommand.settings.rawValue })
    actions.run(BrowserMenuCommand.settings.rawValue)
    #expect(fixture.host.settingsController?.window != nil)
  }

  @Test func aSheetOnThePrivateWindowBlocksSettings() throws {
    let fixture = try FloatingCommandFixture()
    defer { fixture.cleanUp() }
    let owner = try fixture.openPrivateWindow()
    let window = try #require(owner.window as? TestWindow)

    owner.store.showRecentlyClosed()
    #expect(!fixture.host.canPerform(.settings))
    owner.store.sheet = nil
    #expect(fixture.host.canPerform(.settings))

    window.sheetForTest = NSWindow()
    #expect(!fixture.host.canPerform(.settings))
    fixture.host.perform(.settings)
    #expect(fixture.host.settingsController?.window == nil)
  }

  private func commandComma() throws -> NSEvent {
    try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: 0, context: nil, characters: ",",
        charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43))
  }
}

@MainActor
private final class FloatingCommandFixture {
  let root = FileManager.default.temporaryDirectory.appending(path: "floating-\(UUID())")
  let runtime = FloatingCommandRuntime()
  let floating = NativeWidgetMacTestWindow()
  private(set) var host: NativeBrowserHost!
  var keyWindow: NSWindow?

  init() throws {
    var session = BrowserSession.fresh()
    let url = URL(string: "https://localhost:3000/page")!
    let opened = session.open(url)
    let tab = try #require(opened)
    session.updateTab(tab, url: url, title: "Page")
    let workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "session.json")),
      initialSession: session)
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .hiddenProbe, usesPrimaryWindow: false,
      keyWindow: { [weak self] in self?.keyWindow })
    try host.restore()
  }

  /// A private window with one page, holding the keyboard.
  func openPrivateWindow() throws -> PrivateBrowserHost.Owner {
    host.perform(.newPrivateWindow)
    let opened = host.privateWindowOwners.first
    let owner = try #require(opened)
    owner.store.perform(.open(URL(string: "https://private.example/page")!))
    keyWindow = owner.window
    return owner
  }

  func cleanUp() {
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

private final class FloatingCommandRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]
  var closedWindows: [String] = []

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }

  override func submitExtensionsOperation(
    _ operation: UInt32, profileID: String, argumentsJSON: Data,
    completion: @escaping (Data?, Int) -> Void
  ) {
    completion(Data(#"{"schemaVersion":1,"extensions":[]}"#.utf8), 0)
  }

  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func createWindowID(_ windowID: String) throws { makeWindow(windowID) }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? { contentView(windowID) }
  override func closeWindowID(_ windowID: String) -> Bool {
    closedWindows.append(windowID)
    return true
  }

  override func createPrivateContextID(
    _ contextID: String, sourceProfileID: String,
    completion: @escaping @MainActor @Sendable (Bool, Error?) -> Void
  ) {
    MainActor.assumeIsolated { completion(true, nil) }
  }
  override func createPrivateWindowID(
    _ windowID: String, contextID: String, tabID: String, url: String
  ) throws { makeWindow(windowID) }
  override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
    windows[windowID]
  }
  override func hostView(forPrivateWindowID windowID: String, contextID: String) -> NSView? {
    contentView(windowID)
  }

  private func makeWindow(_ id: String) {
    MainActor.assumeIsolated { windows[id] = TestWindow() }
  }

  private func contentView(_ id: String) -> NSView? {
    MainActor.assumeIsolated { windows[id]?.contentView }
  }
}

/// Never shown; it only says that it is.
class TestWindow: NSWindow {
  var onScreen = true
  var inThisSpace = true
  var closeCount = 0
  var sheetForTest: NSWindow?

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    isReleasedWhenClosed = false
  }

  override var isVisible: Bool { onScreen }
  override var isOnActiveSpace: Bool { inThisSpace }
  override var attachedSheet: NSWindow? { sheetForTest }
  override func close() { closeCount += 1 }
}

/// The class name prefix, level and Spaces behavior are what marks Chromium's own window.
@objc(NativeWidgetMacTestWindow)
final class NativeWidgetMacTestWindow: TestWindow {
  override init() {
    super.init()
    level = .floating
    collectionBehavior = .canJoinAllSpaces
  }
}

/// An event of a window that is not on screen.
private final class WindowEvent: NSEvent, @unchecked Sendable {
  private let kind: NSEvent.EventType
  private let target: NSWindow
  private let time: TimeInterval

  init(_ kind: NSEvent.EventType, in target: NSWindow, at time: TimeInterval) {
    (self.kind, self.target, self.time) = (kind, target, time)
    super.init()
  }

  required init?(coder: NSCoder) { nil }

  override var type: NSEvent.EventType { kind }
  override var window: NSWindow? { target }
  override var timestamp: TimeInterval { time }
}
