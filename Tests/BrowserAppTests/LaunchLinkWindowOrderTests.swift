// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite(.serialized)
@MainActor
struct LaunchLinkWindowOrderTests {
  @Test func linkStartingAppOpensMiniWindowInFrontOfMainWindow() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }

    fixture.deliverExternalURL("https://example.com/start")
    try fixture.host.restore()

    let mainWindow = try #require(fixture.host.contexts.values.first?.window)
    let mini = try #require(fixture.host.miniWindows.values.first)
    #expect(mini.store.session.selectedPage?.tab.url.absoluteString == "https://example.com/start")
    #expect(fixture.events.isEmpty)

    try fixture.showWindows()

    #expect(
      fixture.events == [
        .orderFront(mainWindow),
        .makeKeyAndOrderFront(mini.window),
      ])
  }

  @Test func aStartForAnAgentShowsEveryWindowBehindTheOtherPrograms() throws {
    let fixture = try LaunchOrderFixture(additionalWindow: true, startsBehind: true)
    defer { fixture.cleanUp() }
    try fixture.host.restore()
    try fixture.showWindows()

    let focused = try #require(fixture.workspace.workspace.focusedWindowID)
    let contexts = fixture.host.contexts
    let front = try #require(contexts[focused]?.window)
    let other = try #require(contexts.values.first { $0.id != focused }?.window)
    #expect(fixture.events == [.orderBack(front), .orderBack(other)])
    #expect(contexts.values.allSatisfy { !$0.mayTakeKeyboard })
  }

  @Test func aStartForAnAgentLeavesTheSetupToTheNextStartByTheUser() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))
    let fixture = try LaunchOrderFixture(firstRunMarker: marker, startsBehind: true)
    defer { fixture.cleanUp() }
    try fixture.host.restore()
    try fixture.showWindows()

    let window = try #require(fixture.mainWindow)
    #expect(fixture.presentedFirstRunSetup == nil)
    #expect(fixture.events == [.orderBack(window)])
    #expect(FileManager.default.fileExists(atPath: marker.path))
  }

  @Test func linkArrivingBeforeTheWindowsOpensMiniWindowInFront() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    let mainWindow = try #require(fixture.host.contexts.values.first?.window)
    #expect(fixture.events.isEmpty)

    fixture.deliverExternalURL("https://example.com/early")
    let mini = try #require(fixture.host.miniWindows.values.first)
    #expect(fixture.events.isEmpty)

    try fixture.showWindows()

    #expect(
      fixture.events == [
        .orderFront(mainWindow),
        .makeKeyAndOrderFront(mini.window),
      ])
  }

  @Test func linkStartingAppOnFirstRunOpensMiniWindowInFrontAfterSetupCloses() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))

    let fixture = try LaunchOrderFixture(firstRunMarker: marker)
    defer { fixture.cleanUp() }

    fixture.deliverExternalURL("https://example.com/first-run")
    try fixture.host.restore()

    let mainWindow = try #require(fixture.host.contexts.values.first?.window)
    let mini = try #require(fixture.host.miniWindows.values.first)
    #expect(fixture.events.isEmpty)

    try fixture.showWindows()
    let setup = try #require(fixture.presentedFirstRunSetup)
    #expect(fixture.events.isEmpty)

    setup.window.close()

    #expect(fixture.host.firstRunSetup == nil)
    #expect(
      fixture.events == [
        .orderFront(mainWindow),
        .makeKeyAndOrderFront(mini.window),
      ])
  }

  /// Nothing comes before the browser window: no splash, no sound, no wait.
  @Test func aStartShowsTheBrowserWindowRightAway() throws {
    let fixture = try LaunchOrderFixture(holdsWindowsBack: false)
    defer { fixture.cleanUp() }
    try fixture.host.restore()
    let window = try #require(fixture.mainWindow)
    #expect(fixture.events == [.makeKeyAndOrderFront(window)])
    #expect(fixture.presentedFirstRunSetup == nil)
  }

  @Test func theFirstStartShowsSetupRightAway() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))
    let fixture = try LaunchOrderFixture(firstRunMarker: marker, holdsWindowsBack: false)
    defer { fixture.cleanUp() }
    try fixture.host.restore()
    let setup = try #require(fixture.presentedFirstRunSetup)
    #expect(setup.model.steps == FirstRunStep.allCases && fixture.events.isEmpty)
  }

  @Test func linkWhileAlreadyRunningOpensMiniWindowImmediatelyInFront() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    try fixture.showWindows()
    let mainWindow = try #require(fixture.host.contexts.values.first?.window)
    #expect(fixture.events == [.makeKeyAndOrderFront(mainWindow)])

    fixture.deliverExternalURL("https://example.com/running")
    let mini = try #require(fixture.host.miniWindows.values.first)
    #expect(
      fixture.events == [
        .makeKeyAndOrderFront(mainWindow),
        .makeKeyAndOrderFront(mini.window),
      ])
  }

  @Test func launchWithoutExternalLinkMakesFocusedBrowserWindowKey() throws {
    let fixture = try LaunchOrderFixture(additionalWindow: true)
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    try fixture.showWindows()

    let focusedID = try #require(fixture.workspace.workspace.focusedWindowID)
    let focusedWindow = try #require(fixture.host.contexts[focusedID]?.window)
    let backgroundWindow = try #require(
      fixture.host.contexts.values.first { $0.id != focusedID }?.window)
    #expect(
      fixture.events == [
        .orderFront(backgroundWindow),
        .makeKeyAndOrderFront(focusedWindow),
      ])
  }

  @Test func runtimeQuitKeepsTheWindowsHidden() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    fixture.runtime.quittingForTest = true

    try fixture.showWindows()

    #expect(fixture.events.isEmpty)
  }

  @Test func routerQuitKeepsTheWindowsHidden() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    fixture.host.events.router.prepareForQuit()

    try fixture.showWindows()

    #expect(fixture.events.isEmpty)
  }

  @Test func runtimeQuitSuppressesShowBrowserWindowsWhenFirstRunSetupCloses() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))

    let fixture = try LaunchOrderFixture(firstRunMarker: marker)
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    try fixture.showWindows()
    let setup = try #require(fixture.presentedFirstRunSetup)
    #expect(fixture.events.isEmpty)

    fixture.runtime.quittingForTest = true
    setup.window.close()

    #expect(fixture.host.firstRunSetup == nil)
    #expect(fixture.events.isEmpty)
  }

  @Test func routerQuitSuppressesShowBrowserWindowsWhenFirstRunSetupCloses() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))

    let fixture = try LaunchOrderFixture(firstRunMarker: marker)
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    try fixture.showWindows()
    let setup = try #require(fixture.presentedFirstRunSetup)
    #expect(fixture.events.isEmpty)

    fixture.host.events.router.prepareForQuit()
    setup.window.close()

    #expect(fixture.host.firstRunSetup == nil)
    #expect(fixture.events.isEmpty)
  }

  @Test func runtimeQuitKeepsSetupHidden() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))

    let fixture = try LaunchOrderFixture(firstRunMarker: marker)
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    fixture.runtime.quittingForTest = true

    try fixture.showWindows()

    #expect(fixture.presentedFirstRunSetup == nil)
    #expect(fixture.host.firstRunSetup == nil)
    #expect(fixture.events.isEmpty)
  }

  @Test func routerQuitKeepsSetupHidden() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))

    let fixture = try LaunchOrderFixture(firstRunMarker: marker)
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    fixture.host.events.router.prepareForQuit()

    try fixture.showWindows()

    #expect(fixture.presentedFirstRunSetup == nil)
    #expect(fixture.host.firstRunSetup == nil)
    #expect(fixture.events.isEmpty)
  }

  @Test func detachClearsFirstRunSetupOnCloseAndDoesNotRevealWindows() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))

    let fixture = try LaunchOrderFixture(firstRunMarker: marker)
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    try fixture.showWindows()
    let setup = try #require(fixture.presentedFirstRunSetup)
    #expect(setup.onClose != nil)
    #expect(fixture.host.firstRunSetup === setup)

    fixture.host.detach()

    #expect(setup.onClose == nil)
    #expect(fixture.host.firstRunSetup == nil)
    #expect(fixture.events.isEmpty)
  }

  @Test func shortcutsLeaveThePagesAloneDuringSetup() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))
    let fixture = try LaunchOrderFixture(firstRunMarker: marker)
    defer { fixture.cleanUp() }
    let store = try fixture.restoreWithThreeTabs()
    let selected = store.session.selectedPage?.tab.id
    let controlTab = try keyDown("\t", keyCode: 48, .control)

    try fixture.showWindows()
    #expect(fixture.host.firstRunSetup != nil)
    #expect(!fixture.host.routeShortcut(controlTab))

    #expect(fixture.events.isEmpty)
    #expect(store.session.selectedPage?.tab.id == selected)
  }

  @Test func controlTabLeavesThePageAloneBehindAnOverlay() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }
    let store = try fixture.restoreWithThreeTabs()
    try fixture.showWindows()
    let tabs = store.session.selectedSpace.tabs.map(\.id)
    let controlTab = try keyDown("\t", keyCode: 48, .control)
    let shiftControlTab = try keyDown("\t", keyCode: 48, [.control, .shift])

    store.showCommand()
    #expect(!fixture.host.routeShortcut(controlTab))
    #expect(!fixture.host.routeShortcut(shiftControlTab))
    store.dismissCommand()

    #expect(store.showLibraryDrawer(.spaces))
    #expect(!fixture.host.routeShortcut(controlTab))
    store.closeLibraryDrawer()

    store.sheet = .downloads(profileID: store.session.selectedSpace.profileID)
    #expect(!fixture.host.routeShortcut(controlTab))
    store.sheet = nil
    #expect(store.session.selectedPage?.tab.id == tabs[2])

    #expect(fixture.host.routeShortcut(controlTab))
    store.tabSwitcher.commit(store: store)
    #expect(store.session.selectedPage?.tab.id == tabs[0])
  }

  private func keyDown(
    _ characters: String, keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags
  ) throws -> NSEvent {
    try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: keyCode))
  }
}

private enum WindowOrderEvent: Equatable {
  case orderFront(ObjectIdentifier)
  case makeKeyAndOrderFront(ObjectIdentifier)
  case orderBack(ObjectIdentifier)

  static func orderFront(_ window: NSWindow) -> Self {
    .orderFront(ObjectIdentifier(window))
  }

  static func makeKeyAndOrderFront(_ window: NSWindow) -> Self {
    .makeKeyAndOrderFront(ObjectIdentifier(window))
  }

  static func orderBack(_ window: NSWindow) -> Self {
    .orderBack(ObjectIdentifier(window))
  }
}

@MainActor
private final class LaunchOrderFixture {
  let root = FileManager.default.temporaryDirectory.appending(path: "launch-order-\(UUID())")
  let workspace: BrowserWorkspaceStore
  let runtime = LaunchOrderRuntime()
  var host: NativeBrowserHost!
  var pendingReveal: (() -> Void)?
  var presentedFirstRunSetup: FirstRunSetupWindow?
  private let previousExternalLinkPreference: Any?

  var events: [WindowOrderEvent] { runtime.events }

  var mainWindow: NSWindow? { host.contexts.values.first?.window }

  init(
    additionalWindow: Bool = false, firstRunMarker: URL? = nil, startsBehind: Bool = false,
    holdsWindowsBack: Bool = true
  ) throws {
    let defaults = UserDefaults.standard
    previousExternalLinkPreference = defaults.object(forKey: "externalLinksInMainWindow")
    defaults.set(false, forKey: "externalLinksInMainWindow")

    let file = WorkspaceFile(
      url: root.appending(path: "workspace.json"),
      legacySessionURL: root.appending(path: "session.json"))
    workspace = try BrowserWorkspaceStore(file: file, initialSession: BrowserSession.fresh())
    if additionalWindow {
      _ = try workspace.newWindow(from: workspace.workspace.focusedWindowID)
    }

    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime),
      workspace: workspace,
      presentation: .visible,
      usesPrimaryWindow: false,
      firstRunMarker: firstRunMarker,
      keyWindow: { [weak self] in self?.runtime.keyWindow },
      revealWindows: { [weak self] action in
        if holdsWindowsBack { self?.pendingReveal = action } else { action() }
      },
      presentFirstRunSetup: { [weak self] setup in
        self?.presentedFirstRunSetup = setup
      },
      startsBehind: startsBehind)
  }

  /// Restores the host with the last of three tabs selected. The windows are still hidden.
  func restoreWithThreeTabs() throws -> BrowserStore {
    try host.restore()
    let store = try #require(host.contexts.values.first?.store)
    for name in ["one", "two", "three"] {
      store.perform(.open(URL(string: "https://\(name).example")!))
    }
    return store
  }

  func deliverExternalURL(_ urlString: String) {
    let event = NSAppleEventDescriptor(
      eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
      targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    event.setParam(NSAppleEventDescriptor(string: urlString), forKeyword: keyDirectObject)
    host.handleURL(event, reply: NSAppleEventDescriptor.null())
  }

  func showWindows() throws {
    let reveal = try #require(pendingReveal)
    pendingReveal = nil
    reveal()
  }

  func cleanUp() {
    let defaults = UserDefaults.standard
    if let previousExternalLinkPreference {
      defaults.set(previousExternalLinkPreference, forKey: "externalLinksInMainWindow")
    } else {
      defaults.removeObject(forKey: "externalLinksInMainWindow")
    }
    presentedFirstRunSetup?.onClose = nil
    presentedFirstRunSetup?.window.close()
    host.detach()
    for window in runtime.windows.values { window.close() }
    try? FileManager.default.removeItem(at: root)
  }
}

private final class LaunchOrderRecordingWindow: NSWindow {
  var onEvent: ((WindowOrderEvent) -> Void)?

  override func orderFront(_ sender: Any?) {
    onEvent?(.orderFront(self))
  }

  override func makeKeyAndOrderFront(_ sender: Any?) {
    onEvent?(.makeKeyAndOrderFront(self))
  }

  override func orderBack(_ sender: Any?) {
    onEvent?(.orderBack(self))
  }
}

private final class LaunchOrderRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: LaunchOrderRecordingWindow] = [:]
  var events: [WindowOrderEvent] = []
  weak var keyWindow: NSWindow?
  nonisolated(unsafe) var quittingForTest = false

  override var isQuitting: Bool { quittingForTest }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {}

  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = LaunchOrderRecordingWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.onEvent = { [weak self] event in
        self?.events.append(event)
        if event == .makeKeyAndOrderFront(window) { self?.keyWindow = window }
      }
      windows[windowID] = window
    }
  }

  override func closeWindowID(_ windowID: String) -> Bool { true }
  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
}
