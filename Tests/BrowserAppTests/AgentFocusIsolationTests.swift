// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import BrowserTestSupport
  import ChromiumBridge
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  @Suite(.serialized)
  @MainActor
  struct AgentFocusIsolationTests {
    private func makeFixture() async throws
      -> (BrowserStore, BrowserTab, AgentFocusTestRuntime, BrowserEngine)
    {
      let (store, opener) = try makeStore()
      let runtime = AgentFocusTestRuntime()
      let engine = try BrowserEngine(
        events: BrowserRuntimeEvents(runtime: runtime), windowID: "agent-focus-window", store: store,
        presentsNativePanels: false)
      store.library.onLoad = nil
      engine.reconcile()
      #expect(await eventually { engine.liveTabs.contains(opener.id) })
      return (store, opener, runtime, engine)
    }

    @Test func newTabOpenedByAgentInVisibleTabStaysBehindUntilPersonActs() async throws {
      let (store, opener, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      let profile = store.session.selectedSpace.profileID.uuidString
      AgentTabUse.shared.recordAgentInput(in: opener.id)

      // Agent triggers a foreground new tab while opener is the visible tab.
      let agentChild = UUID()
      runtime.owners[agentChild.uuidString] = engine.windowID
      runtime.onNewTab?(
        agentChild.uuidString, profile, "https://example.com/agent-child", opener.id.uuidString, true)
      #expect(store.session.selectedPage?.tab.id == opener.id)
      #expect(AgentTabUse.shared.isLastInputByAgent(agentChild))

      // Person clicks or types in opener -> flips last input back to person immediately.
      AgentTabUse.shared.recordPersonInput(in: opener.id)
      #expect(!AgentTabUse.shared.isLastInputByAgent(opener.id))

      let personChild = UUID()
      runtime.owners[personChild.uuidString] = engine.windowID
      runtime.onNewTab?(
        personChild.uuidString, profile, "https://example.com/person-child", opener.id.uuidString, true)
      #expect(store.session.selectedPage?.tab.id == personChild)
    }

    @Test func agentActivationRequestIsIgnoredWhileNotificationAndPiPBackToTabStillWork() async throws {
      let (store, first, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      let opened = store.session.openBlankTab(in: store.session.selectedSpaceID, foreground: false)
      let second = try #require(opened)
      runtime.owners[second.uuidString] = engine.windowID
      engine.liveTabs.insert(second)
      #expect(store.session.selectedPage?.tab.id == first.id)

      // Agent input in `second` suppresses engine-originated activation requests.
      AgentTabUse.shared.recordAgentInput(in: second)
      engine.handleTabActivationRequest(second.uuidString, hasRecentNotificationClick: false)
      #expect(store.session.selectedPage?.tab.id == first.id)

      // A website notification click still selects the tab.
      engine.handleTabActivationRequest(second.uuidString, hasRecentNotificationClick: true)
      #expect(store.session.selectedPage?.tab.id == second)

      // Switch back to `first`, keep `second` as agent-driven, and verify PiP "Back to Tab" works.
      store.selectPage(first.id)
      #expect(store.session.selectedPage?.tab.id == first.id)
      engine.performPictureInPicture(.backToTab, tabID: second)
      #expect(store.session.selectedPage?.tab.id == second)
    }

    private func makeStore() throws -> (BrowserStore, BrowserTab) {
      let profile = BrowserProfile(name: "Personal")
      let opener = BrowserTab(url: URL(string: "https://example.com/start")!)
      let space = BrowserSpace(
        profileID: profile.id, name: "Work", symbol: "globe", tint: .ocean,
        tabs: [opener], selectedTabID: opener.id)
      return (
        BrowserStore(
          session: try BrowserSession(
            profiles: [profile], spaces: [space], selectedSpaceID: space.id)), opener
      )
    }
  }

  private final class AgentFocusTestRuntime: ARCChromiumRuntime, @unchecked Sendable {
    nonisolated(unsafe) var owners: [String: String] = [:]

    override func isWindowOpenID(_ windowID: String) -> Bool { true }

    override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
      completion(nil)
    }

    override func openTabID(
      _ tabID: String, profileID: String, windowID: String, url: String
    ) throws {
      owners[tabID] = windowID
    }

    override func windowID(forTabID tabID: String) -> String? { owners[tabID] }
    override func placeTabIDs(
      _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
    ) -> Bool { true }
    override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }
    override func refreshDownloads(forProfileID profileID: String) {}
    override func exitPictureInPicture(inTabID tabID: String) {}
  }
#endif
