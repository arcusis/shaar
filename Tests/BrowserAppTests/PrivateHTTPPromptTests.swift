// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@MainActor @Test func cancelledPrivateHTTPNewTabDoesNotPromptAgain() throws {
  let firstTabID = UUID()
  let session = try BrowserSession.privateWindow(
    sourceProfileID: UUID(), firstTabID: firstTabID)
  let store = BrowserStore(privateSession: session)
  let page = PrivatePageSession(
    runtime: ARCChromiumRuntime(), contextID: UUID().uuidString,
    windowID: UUID().uuidString, firstTabID: firstTabID, store: store)
  let httpURL = try #require(URL(string: "http://example.test/private"))
  let startURL = try #require(URL(string: "about:blank"))

  store.perform(.open(httpURL))
  #expect(page.pendingHTTP == httpURL)
  let pendingTabID = try #require(store.session.selectedPage?.tab.id)
  page.cancelHTTP()
  #expect(page.pendingHTTP == nil)

  store.openTab()
  #expect(page.pendingHTTP == nil)
  #expect(store.session.page(forTabID: pendingTabID)?.tab.url == startURL)
}

@MainActor @Test func confirmingPrivateHTTPMakesTabLiveAndAttachesNativeView() throws {
  let firstTabID = UUID()
  let session = try BrowserSession.privateWindow(
    sourceProfileID: UUID(), firstTabID: firstTabID)
  let store = BrowserStore(privateSession: session)
  let runtime = PrivateHTTPRuntime()
  let page = PrivatePageSession(
    runtime: runtime, contextID: UUID().uuidString,
    windowID: UUID().uuidString, firstTabID: firstTabID, store: store)
  defer { page.stopSleepingTabWatch() }
  let httpURL = try #require(URL(string: "http://example.test/private"))

  store.perform(.open(httpURL))
  let pendingTabID = try #require(store.session.selectedPage?.tab.id)
  #expect(!page.liveTabs.contains(pendingTabID))

  // Wrap PrivateInspectorPage directly (never BrowserWindow with .alert) offscreen.
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
    styleMask: [], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.orderOut(nil)
  defer { window.close() }
  let host = NSHostingView(rootView: PrivateInspectorPage(session: page, tabID: pendingTabID))
  window.contentView = host
  host.layoutSubtreeIfNeeded()
  window.displayIfNeeded()

  page.confirmHTTP(useHTTPS: false)
  RunLoop.main.run(until: Date().addingTimeInterval(0.05))
  host.layoutSubtreeIfNeeded()

  #expect(page.liveTabs.contains(pendingTabID))
  #expect(runtime.openedTabIDs == [pendingTabID.uuidString])
  #expect(runtime.selectedTabIDs == [pendingTabID.uuidString])
  #expect(runtime.nativeView.superview != nil)
}

@MainActor @Test func pendingPrivateHTTPDoesNotEvictSiblingLiveTab() throws {
  let firstTabID = UUID()
  let session = try BrowserSession.privateWindow(
    sourceProfileID: UUID(), firstTabID: firstTabID)
  let store = BrowserStore(privateSession: session)
  let runtime = PrivateHTTPRuntime()
  runtime.openedTabIDs.append(firstTabID.uuidString)
  let page = PrivatePageSession(
    runtime: runtime, contextID: UUID().uuidString,
    windowID: UUID().uuidString, firstTabID: firstTabID, store: store)
  defer { page.stopSleepingTabWatch() }
  let httpURL = try #require(URL(string: "http://example.test/pending"))

  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
    styleMask: [], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.orderOut(nil)
  defer { window.close() }
  let host = NSHostingView(rootView: PrivateInspectorPage(session: page, tabID: firstTabID))
  window.contentView = host
  host.layoutSubtreeIfNeeded()
  window.displayIfNeeded()

  let container = try #require(runtime.nativeView.superview as? ChromiumPageContainerView)
  #expect(!runtime.nativeView.isHidden)
  #expect(container.pageView === runtime.nativeView)

  store.perform(.open(httpURL))
  let pendingTabID = try #require(store.session.selectedPage?.tab.id)
  #expect(pendingTabID != firstTabID)
  #expect(page.liveTabs.contains(firstTabID))
  #expect(!page.liveTabs.contains(pendingTabID))

  host.rootView = PrivateInspectorPage(session: page, tabID: pendingTabID)
  RunLoop.main.run(until: Date().addingTimeInterval(0.05))
  host.layoutSubtreeIfNeeded()
  window.displayIfNeeded()

  #expect(runtime.nativeView.superview === container)
  #expect(runtime.nativeView.isHidden)
  #expect(container.pageView == nil)
}

@MainActor
private final class PrivateHTTPRuntime: ARCChromiumRuntime {
  let nativeView = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
  var openedTabIDs: [String] = []
  var selectedTabIDs: [String] = []

  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {
    openedTabIDs.append(tabID)
  }

  override func selectPrivateTabID(
    _ tabID: String, windowID: String, contextID: String
  ) -> Bool {
    selectedTabIDs.append(tabID)
    return true
  }

  override func view(forPrivateTabID tabID: String, windowID: String, contextID: String) -> NSView?
  {
    openedTabIDs.contains(tabID) ? nativeView : nil
  }
}
