// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

/// Private windows stay in Chromium for now, also for the services on the list.
@Suite(.serialized) @MainActor
struct PrivateWindowEngineTests {
  private static let netflix = URL(string: "https://www.netflix.com/browse")!

  @Test func aListedServiceOpensInChromium() async throws {
    let tabID = UUID()
    let profileID = UUID()
    let runtime = PrivateChromiumRuntime()
    let store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(
        sourceProfileID: profileID, firstTabID: tabID))
    let page = PrivatePageSession(
      runtime: runtime, contextID: UUID().uuidString, windowID: UUID().uuidString,
      firstTabID: tabID, store: store)
    defer { page.stopSleepingTabWatch() }
    let rules = store.preferences.pageEngineRules(for: profileID)
    #expect(rules.engine(for: Self.netflix) == .webKit)

    #expect(page.navigateCurrentPage(to: Self.netflix))
    #expect(runtime.navigated == [Self.netflix.absoluteString])
    #expect(page.liveTabs == [tabID])

    store.openTab()
    #expect(page.navigateCurrentPage(to: Self.netflix))
    #expect(runtime.navigated.count == 2)
    #expect(page.liveTabs.count == 2)
    #expect(runtime.visits.isEmpty)
    let savedStores = await WebKitProfileData().savedStores()
    #expect(!savedStores.contains(profileID))
  }

  /// The part that shows WebKit pages refuses a private window too, whoever asks it.
  @Test func aPrivateWindowMakesNoWebKitStoreAndNoHistory() async throws {
    var storesMade = 0
    let runtime = PrivateChromiumRuntime()
    let store = BrowserStore(privateSession: .fresh())
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), store: store,
      webKitTabs: WebKitTabs(
        isEnabled: true,
        stores: WebKitStores { _ in
          storesMade += 1
          return .nonPersistent()
        }))
    defer {
      engine.webKitTabs.closeAll()
      engine.suspensionTask?.cancel()
    }
    let profileID = store.session.selectedSpace.profileID
    #expect(!engine.webKitTabs.open(UUID(), profileID: profileID, address: Self.netflix))
    let target = SiteControlTarget(tabID: UUID(), profileID: profileID, url: Self.netflix)
    #expect(!engine.offersWebKit(for: target))
    #expect(engine.webKitTabs.ids.isEmpty)
    #expect(storesMade == 0)
    #expect(runtime.visits.isEmpty)
  }
}

/// Private tabs that open and navigate, without an engine.
private final class PrivateChromiumRuntime: WebKitTestRuntime, @unchecked Sendable {
  nonisolated(unsafe) var navigated: [String] = []

  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {}

  override func selectPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    true
  }

  override func navigatePrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) -> Bool {
    navigated.append(url)
    return true
  }
}
