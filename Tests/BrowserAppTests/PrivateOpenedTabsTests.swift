// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation
import Testing

@testable import ArcusisBrowser

@MainActor
private final class PrivateOpenedTabsTestRuntime: ARCChromiumRuntime {
  nonisolated(unsafe) var quittingForTest = false
  nonisolated(unsafe) var windows: [String: NSWindow] = [:]
  nonisolated(unsafe) var containers: [String: NSView] = [:]
  nonisolated(unsafe) var openedTabs: [[String]] = []
  nonisolated(unsafe) var selectedTabs: [[String]] = []
  nonisolated(unsafe) var closedTabs: [[String]] = []

  override var isQuitting: Bool { quittingForTest }

  override func createPrivateContextID(
    _ contextID: String, sourceProfileID: String,
    completion: @escaping @MainActor @Sendable (Bool, Error?) -> Void
  ) {
    completion(true, nil)
  }

  override func createPrivateWindowID(
    _ windowID: String, contextID: String, tabID: String, url: String
  ) throws {
    windows[windowID] = MainActor.assumeIsolated {
      NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled, .closable], backing: .buffered, defer: false)
    }
    containers[windowID] = MainActor.assumeIsolated {
      NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }
  }

  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {
    openedTabs.append([contextID, windowID, tabID, url])
  }

  override func selectPrivateTabID(
    _ tabID: String, windowID: String, contextID: String
  ) -> Bool {
    selectedTabs.append([contextID, windowID, tabID])
    return true
  }

  override func closePrivateTabID(
    _ tabID: String, windowID: String, contextID: String,
    completion: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    closedTabs.append([contextID, windowID, tabID])
    completion(true)
  }

  override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
    windows[windowID]
  }

  override func hostView(forPrivateWindowID windowID: String, contextID: String) -> NSView? {
    containers[windowID]
  }

  override func closePrivateWindowID(
    _ windowID: String, contextID: String,
    completion: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    windows.removeValue(forKey: windowID)
    containers.removeValue(forKey: windowID)
    completion(true)
  }

  override func releasePrivateContextID(_ contextID: String) -> Bool { true }
}

@Suite @MainActor
struct PrivateOpenedTabsTests {
  @Test func foregroundWebPageOpensAsSelectedPrivateTabInOwningWindow() throws {
    let runtime = PrivateOpenedTabsTestRuntime()
    let profile = UUID().uuidString
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false, sourceProfileID: { profile })
    host.installCallbacks()
    defer { host.detach() }

    try host.openWindow()
    try host.openWindow()
    let first = try #require(host.ownedWindows.first)
    let other = try #require(host.ownedWindows.first { $0.windowID != first.windowID })
    let openerID = try #require(first.store.session.selectedPage?.tab.id)
    let openedID = UUID()
    let callback = try #require(runtime.onPrivateTabOpened)

    let accepted = callback(
      first.contextID, first.windowID, openedID.uuidString,
      "https://opened.example/article", openerID.uuidString, true)

    #expect(accepted)
    #expect(first.store.tabs.map(\.id) == [openerID.uuidString, openedID.uuidString])
    #expect(first.store.selectedTab?.id == openedID.uuidString)
    #expect(first.store.selectedTab?.url == "https://opened.example/article")
    #expect(first.page.liveTabs.contains(openedID))
    #expect(runtime.openedTabs.isEmpty)
    #expect(runtime.selectedTabs == [[first.contextID, first.windowID, openedID.uuidString]])
    #expect(other.store.tabs.count == 1)

    runtime.onPrivateTabChanged?(
      first.contextID, first.windowID, openedID.uuidString,
      "https://opened.example/article", "Opened Article", false, false, false)
    #expect(first.store.selectedTab?.title == "Opened Article")

    runtime.onPrivateTabClosed?(first.contextID, first.windowID, openedID.uuidString)
    #expect(first.store.tabs.map(\.id) == [openerID.uuidString])
    #expect(!first.page.liveTabs.contains(openedID))
  }

  @Test func backgroundWebPageOpensWithoutChangingPrivateSelection() throws {
    let runtime = PrivateOpenedTabsTestRuntime()
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false, sourceProfileID: { UUID().uuidString })
    host.installCallbacks()
    defer { host.detach() }

    try host.openWindow()
    let owner = try #require(host.ownedWindows.first)
    let openerID = try #require(owner.store.session.selectedPage?.tab.id)
    let openedID = UUID()
    let callback = try #require(runtime.onPrivateTabOpened)

    let accepted = callback(
      owner.contextID, owner.windowID, openedID.uuidString,
      "https://background.example/page", openerID.uuidString, false)

    #expect(accepted)
    #expect(owner.store.tabs.map(\.id) == [openerID.uuidString, openedID.uuidString])
    #expect(owner.store.selectedTab?.id == openerID.uuidString)
    #expect(owner.page.liveTabs.contains(openedID))
    #expect(runtime.openedTabs.isEmpty)
    #expect(runtime.selectedTabs.isEmpty)
  }

  @Test func blankAndHTTPAddressesOpenAsPrivateTabs() throws {
    let runtime = PrivateOpenedTabsTestRuntime()
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false, sourceProfileID: { UUID().uuidString })
    host.installCallbacks()
    defer { host.detach() }

    try host.openWindow()
    let owner = try #require(host.ownedWindows.first)
    let callback = try #require(runtime.onPrivateTabOpened)
    let emptyURLTab = UUID()
    let blankTab = UUID()
    let httpTab = UUID()

    #expect(callback(owner.contextID, owner.windowID, emptyURLTab.uuidString, "", nil, false))
    #expect(
      callback(owner.contextID, owner.windowID, blankTab.uuidString, "about:blank", nil, false))
    #expect(
      callback(
        owner.contextID, owner.windowID, httpTab.uuidString, "http://plain.example/path", nil, true)
    )

    #expect(owner.store.tabs.first { $0.id == emptyURLTab.uuidString }?.url == "about:blank")
    #expect(owner.store.tabs.first { $0.id == blankTab.uuidString }?.url == "about:blank")
    #expect(
      owner.store.tabs.first { $0.id == httpTab.uuidString }?.url == "http://plain.example/path")
    #expect(owner.page.pendingHTTP == nil)
    #expect(owner.store.selectedTab?.id == httpTab.uuidString)
  }

  @Test func nonWebAddressesAreRejectedInPrivateWindows() throws {
    let runtime = PrivateOpenedTabsTestRuntime()
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false, sourceProfileID: { UUID().uuidString })
    host.installCallbacks()
    defer { host.detach() }

    try host.openWindow()
    let owner = try #require(host.ownedWindows.first)
    let openerID = try #require(owner.store.session.selectedPage?.tab.id)
    let callback = try #require(runtime.onPrivateTabOpened)

    let disallowed = [
      "file:///etc/hosts",
      "file:///tmp/document.html",
      "view-source:https://example.com/",
      "javascript:alert(1)",
      "chrome://settings",
      "devtools://devtools/bundled/inspector.html",
      "data:text/html,hello",
      "http://user:pass@example.com/",
      "not a valid url",
    ]
    for address in disallowed {
      let tabID = UUID()
      let accepted = callback(
        owner.contextID, owner.windowID, tabID.uuidString, address, openerID.uuidString, true)
      #expect(!accepted, "Expected rejection for \(address)")
      #expect(!owner.page.liveTabs.contains(tabID))
    }
    #expect(owner.store.tabs.map(\.id) == [openerID.uuidString])
    #expect(owner.store.selectedTab?.id == openerID.uuidString)
    #expect(runtime.selectedTabs.isEmpty)
  }

  @Test func unknownWindowMismatchedContextAndDuplicateTabsAreRejected() throws {
    let runtime = PrivateOpenedTabsTestRuntime()
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false, sourceProfileID: { UUID().uuidString })
    host.installCallbacks()
    defer { host.detach() }

    try host.openWindow()
    let owner = try #require(host.ownedWindows.first)
    let openerID = try #require(owner.store.session.selectedPage?.tab.id)
    let callback = try #require(runtime.onPrivateTabOpened)

    #expect(
      !callback(
        owner.contextID, UUID().uuidString, UUID().uuidString, "https://example.com/", nil, true))
    #expect(
      !callback(
        UUID().uuidString, owner.windowID, UUID().uuidString, "https://example.com/", nil, true))
    #expect(
      !callback(
        owner.contextID, owner.windowID, "not-a-uuid", "https://example.com/", nil, true))
    #expect(
      !callback(
        owner.contextID, owner.windowID, openerID.uuidString, "https://example.com/", nil, true))

    // A previously closed tab ID cannot be reopened via native tab insertion.
    let closedTabID = UUID()
    #expect(
      callback(
        owner.contextID, owner.windowID, closedTabID.uuidString, "https://closed.example/",
        openerID.uuidString, false))
    owner.store.closeTab(closedTabID)
    owner.page.tabClosed(closedTabID)
    #expect(
      !callback(
        owner.contextID, owner.windowID, closedTabID.uuidString, "https://closed.example/",
        openerID.uuidString, false))
    #expect(!owner.page.liveTabs.contains(closedTabID))

    // Foreign opener IDs are ignored while still opening the tab in its owning private window.
    let foreignOpenerTabID = UUID()
    #expect(
      callback(
        owner.contextID, owner.windowID, foreignOpenerTabID.uuidString,
        "https://foreign-opener.example/", UUID().uuidString, false))
    #expect(owner.page.liveTabs.contains(foreignOpenerTabID))

    runtime.quittingForTest = true
    #expect(
      !callback(
        owner.contextID, owner.windowID, UUID().uuidString, "https://quitting.example/", nil, true))
    runtime.quittingForTest = false

    owner.page.retireInspectors()
    #expect(
      !callback(
        owner.contextID, owner.windowID, UUID().uuidString, "https://retired.example/", nil, true))
  }

  @Test func detachClearsOpenedTabCallbackAndStopsHandling() throws {
    let runtime = PrivateOpenedTabsTestRuntime()
    let host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: false, sourceProfileID: { UUID().uuidString })
    host.installCallbacks()
    try host.openWindow()
    let owner = try #require(host.ownedWindows.first)
    #expect(runtime.onPrivateTabOpened != nil)

    host.detach()

    #expect(runtime.onPrivateTabOpened == nil)
    #expect(
      !owner.page.tabOpened(
        UUID(), url: "https://after-detach.example/", openerID: nil, foreground: true))
  }

  @Test func bridgeRegistersAndDeliversForegroundAndBackgroundWebTabs() {
    let foregroundPayload: [String: Any] = [
      "schemaVersion": 1,
      "kind": "opened",
      "openerTabID": "OPENER",
      "url": "https://private.example/doc",
      "foreground": true,
    ]
    let foreground = ARCProbePrivateShaarTabOpenedDispatch(
      foregroundPayload, nil, nil, nil, nil, false, false, true, true, true)
    #expect(foreground["callbackCount"] as? Int == 1)
    #expect(foreground["closedCount"] as? Int == 0)
    #expect(foreground["registeredInTabs"] as? Bool == true)
    #expect(foreground["registeredInWindow"] as? Bool == true)
    #expect(foreground["registeredDuringCallback"] as? Bool == true)
    #expect(foreground["callbackURL"] as? String == "https://private.example/doc")
    #expect(foreground["callbackOpener"] as? String == foreground["ownedOpenerTabID"] as? String)
    #expect(foreground["callbackForeground"] as? Bool == true)

    let backgroundPayload: [String: Any] = [
      "schemaVersion": 1,
      "kind": "opened",
      "openerTabID": UUID().uuidString,
      "url": "",
      "foreground": false,
    ]
    let background = ARCProbePrivateShaarTabOpenedDispatch(
      backgroundPayload, nil, nil, nil, nil, false, false, true, true, true)
    #expect(background["callbackCount"] as? Int == 1)
    #expect(background["closedCount"] as? Int == 0)
    #expect(background["registeredInTabs"] as? Bool == true)
    #expect(background["callbackURL"] as? String == "about:blank")
    #expect(background["callbackOpener"] as? String == "")
    #expect(background["callbackForeground"] as? Bool == false)
  }

  @Test func bridgeRejectsAndClosesNonWebAddressesImmediately() {
    let disallowed: [Any] = [
      "file:///etc/hosts",
      "view-source:https://example.com/",
      "javascript:alert(1)",
      "chrome://settings",
      "data:text/html,hello",
      "http://user:pass@example.com/",
      42,
    ]
    for address in disallowed {
      let payload: [String: Any] = [
        "schemaVersion": 1,
        "kind": "opened",
        "openerTabID": "OPENER",
        "url": address,
        "foreground": true,
      ]
      let result = ARCProbePrivateShaarTabOpenedDispatch(
        payload, nil, nil, nil, nil, false, false, true, true, true)
      #expect(result["callbackCount"] as? Int == 0)
      #expect(result["closedCount"] as? Int == 1)
      #expect(result["registeredInTabs"] as? Bool == false)
      #expect(result["registeredInWindow"] as? Bool == false)
    }
  }

  @Test func bridgeRejectsAndClosesInvalidSchemaSessionWindowAndRetiredTab() {
    let validPayload: [String: Any] = [
      "schemaVersion": 1,
      "kind": "opened",
      "openerTabID": "OPENER",
      "url": "https://example.com/",
      "foreground": true,
    ]

    for badVersion in [0, 2, true] as [Any] {
      var payload = validPayload
      payload["schemaVersion"] = badVersion
      let result = ARCProbePrivateShaarTabOpenedDispatch(
        payload, nil, nil, nil, nil, false, false, true, true, true)
      #expect(result["callbackCount"] as? Int == 0)
      #expect(result["closedCount"] as? Int == 1)
      #expect(result["registeredInTabs"] as? Bool == false)
    }

    // Mismatched context, mismatched profile, unknown window, and closing window all close.
    let wrongContext = ARCProbePrivateShaarTabOpenedDispatch(
      validPayload, UUID().uuidString, nil, nil, nil, false, false, true, true, true)
    #expect(wrongContext["callbackCount"] as? Int == 0)
    #expect(wrongContext["closedCount"] as? Int == 1)

    let wrongProfile = ARCProbePrivateShaarTabOpenedDispatch(
      validPayload, nil, UUID().uuidString, nil, nil, false, false, true, true, true)
    #expect(wrongProfile["callbackCount"] as? Int == 0)
    #expect(wrongProfile["closedCount"] as? Int == 1)

    let unknownWindow = ARCProbePrivateShaarTabOpenedDispatch(
      validPayload, nil, nil, UUID().uuidString, nil, false, false, true, true, true)
    #expect(unknownWindow["callbackCount"] as? Int == 0)
    #expect(unknownWindow["closedCount"] as? Int == 1)

    let closingWindow = ARCProbePrivateShaarTabOpenedDispatch(
      validPayload, nil, nil, nil, nil, true, false, true, true, true)
    #expect(closingWindow["callbackCount"] as? Int == 0)
    #expect(closingWindow["closedCount"] as? Int == 1)

    let nonCanonicalTab = ARCProbePrivateShaarTabOpenedDispatch(
      validPayload, nil, nil, nil, "not-a-uuid", false, false, true, true, true)
    #expect(nonCanonicalTab["callbackCount"] as? Int == 0)
    #expect(nonCanonicalTab["closedCount"] as? Int == 1)

    let retiredTab = ARCProbePrivateShaarTabOpenedDispatch(
      validPayload, nil, nil, nil, nil, false, true, true, true, true)
    #expect(retiredTab["callbackCount"] as? Int == 0)
    #expect(retiredTab["closedCount"] as? Int == 1)

    // Duplicate event for an already-live tab leaves it open and ignores the duplicate.
    let duplicateLive = ARCProbePrivateShaarTabOpenedDispatch(
      validPayload, nil, nil, nil, "OPENER", false, false, true, true, true)
    #expect(duplicateLive["callbackCount"] as? Int == 0)
    #expect(duplicateLive["closedCount"] as? Int == 0)
    #expect(duplicateLive["openerStillLive"] as? Bool == true)

    // Missing native tab handle does nothing.
    let missingHandle = ARCProbePrivateShaarTabOpenedDispatch(
      validPayload, nil, nil, nil, nil, false, false, false, true, true)
    #expect(missingHandle["callbackCount"] as? Int == 0)
    #expect(missingHandle["closedCount"] as? Int == 0)
    #expect(missingHandle["registeredInTabs"] as? Bool == false)
  }

  @Test func bridgeClosesTabWhenCallbackIsMissingOrDeclines() {
    let payload: [String: Any] = [
      "schemaVersion": 1,
      "kind": "opened",
      "openerTabID": "OPENER",
      "url": "https://example.com/",
      "foreground": true,
    ]

    let missingCallback = ARCProbePrivateShaarTabOpenedDispatch(
      payload, nil, nil, nil, nil, false, false, true, false, false)
    #expect(missingCallback["callbackCount"] as? Int == 0)
    #expect(missingCallback["closedCount"] as? Int == 1)
    #expect(missingCallback["registeredInTabs"] as? Bool == false)
    #expect(missingCallback["registeredInWindow"] as? Bool == false)

    let declined = ARCProbePrivateShaarTabOpenedDispatch(
      payload, nil, nil, nil, nil, false, false, true, true, false)
    #expect(declined["callbackCount"] as? Int == 1)
    #expect(declined["closedCount"] as? Int == 1)
    #expect(declined["registeredDuringCallback"] as? Bool == true)
    #expect(declined["registeredInTabs"] as? Bool == false)
    #expect(declined["registeredInWindow"] as? Bool == false)
    #expect(declined["retired"] as? Bool == true)
  }
}
