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
  @Test func linkStartingAppOpensMiniWindowInFrontOfMainWindowAfterDeferredReveal() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }

    fixture.deliverExternalURL("https://example.com/start")
    try fixture.host.restore()

    let mainWindow = try #require(fixture.host.contexts.values.first?.window)
    let mini = try #require(fixture.host.miniWindows.values.first)
    #expect(mini.store.session.selectedPage?.tab.url.absoluteString == "https://example.com/start")
    #expect(fixture.events.isEmpty)

    try fixture.runDeferredReveal()

    #expect(
      fixture.events == [
        .orderFront(mainWindow),
        .makeKeyAndOrderFront(mini.window),
      ])
  }

  @Test func linkArrivingDuringLaunchSplashOpensMiniWindowInFrontAfterReveal() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    let mainWindow = try #require(fixture.host.contexts.values.first?.window)
    #expect(fixture.events.isEmpty)

    fixture.deliverExternalURL("https://example.com/during-splash")
    let mini = try #require(fixture.host.miniWindows.values.first)
    #expect(fixture.events.isEmpty)

    try fixture.runDeferredReveal()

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

    try fixture.runDeferredReveal()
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

  @Test func linkWhileAlreadyRunningOpensMiniWindowImmediatelyInFront() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    try fixture.runDeferredReveal()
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
    try fixture.runDeferredReveal()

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

  @Test func runtimeQuitSuppressesDeferredWorkspaceReveal() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    fixture.runtime.quittingForTest = true

    try fixture.runDeferredReveal()

    #expect(fixture.events.isEmpty)
  }

  @Test func routerQuitSuppressesDeferredWorkspaceReveal() throws {
    let fixture = try LaunchOrderFixture()
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    fixture.host.events.router.prepareForQuit()

    try fixture.runDeferredReveal()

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
    try fixture.runDeferredReveal()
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
    try fixture.runDeferredReveal()
    let setup = try #require(fixture.presentedFirstRunSetup)
    #expect(fixture.events.isEmpty)

    fixture.host.events.router.prepareForQuit()
    setup.window.close()

    #expect(fixture.host.firstRunSetup == nil)
    #expect(fixture.events.isEmpty)
  }

  @Test func runtimeQuitSuppressesDeferredFirstRunPresentation() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))

    let fixture = try LaunchOrderFixture(firstRunMarker: marker)
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    fixture.runtime.quittingForTest = true

    try fixture.runDeferredReveal()

    #expect(fixture.presentedFirstRunSetup == nil)
    #expect(fixture.host.firstRunSetup == nil)
    #expect(fixture.events.isEmpty)
  }

  @Test func routerQuitSuppressesDeferredFirstRunPresentation() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = try #require(try FirstRunState.pendingMarker(in: root))

    let fixture = try LaunchOrderFixture(firstRunMarker: marker)
    defer { fixture.cleanUp() }

    try fixture.host.restore()
    fixture.host.events.router.prepareForQuit()

    try fixture.runDeferredReveal()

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
    try fixture.runDeferredReveal()
    let setup = try #require(fixture.presentedFirstRunSetup)
    #expect(setup.onClose != nil)
    #expect(fixture.host.firstRunSetup === setup)

    fixture.host.detach()

    #expect(setup.onClose == nil)
    #expect(fixture.host.firstRunSetup == nil)
    #expect(fixture.events.isEmpty)
  }
}

private enum WindowOrderEvent: Equatable {
  case orderFront(ObjectIdentifier)
  case makeKeyAndOrderFront(ObjectIdentifier)

  static func orderFront(_ window: NSWindow) -> Self {
    .orderFront(ObjectIdentifier(window))
  }

  static func makeKeyAndOrderFront(_ window: NSWindow) -> Self {
    .makeKeyAndOrderFront(ObjectIdentifier(window))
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

  init(additionalWindow: Bool = false, firstRunMarker: URL? = nil) throws {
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
      deferReveal: { [weak self] action in
        self?.pendingReveal = action
      },
      presentFirstRunSetup: { [weak self] setup in
        self?.presentedFirstRunSetup = setup
      })
  }

  func deliverExternalURL(_ urlString: String) {
    let event = NSAppleEventDescriptor(
      eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
      targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    event.setParam(NSAppleEventDescriptor(string: urlString), forKeyword: keyDirectObject)
    host.handleURL(event, reply: NSAppleEventDescriptor.null())
  }

  func runDeferredReveal() throws {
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
}

private final class LaunchOrderRuntime: ARCShaarRuntime, @unchecked Sendable {
  var windows: [String: LaunchOrderRecordingWindow] = [:]
  var events: [WindowOrderEvent] = []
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
