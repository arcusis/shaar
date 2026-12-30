// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import BrowserTestSupport
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  // Shares AgentTabUse.shared with the other tests in this serialized suite.
  extension AgentTabsTests {
    private func makeFixture() async throws
      -> (BrowserStore, BrowserTab, AgentFocusTestRuntime, BrowserEngine)
    {
      let (store, opener) = try makeStore()
      let runtime = AgentFocusTestRuntime()
      let engine = try BrowserEngine(
        events: BrowserRuntimeEvents(runtime: runtime), windowID: "agent-focus-window",
        store: store,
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
        agentChild.uuidString, profile, "https://example.com/agent-child", opener.id.uuidString,
        true)
      #expect(store.session.selectedPage?.tab.id == opener.id)
      #expect(AgentTabUse.shared.isLastInputByAgent(agentChild))

      // Person clicks or types in opener -> flips last input back to person immediately.
      AgentTabUse.shared.recordPersonInput(in: opener.id)
      #expect(!AgentTabUse.shared.isLastInputByAgent(opener.id))

      let personChild = UUID()
      runtime.owners[personChild.uuidString] = engine.windowID
      runtime.onNewTab?(
        personChild.uuidString, profile, "https://example.com/person-child", opener.id.uuidString,
        true)
      #expect(store.session.selectedPage?.tab.id == personChild)
    }

    @Test func accessibilityPressSevenSecondsAfterAgentInputSelectsNewTab() async throws {
      let (store, opener, runtime, engine) = try await makeFixture()
      let origin = ContinuousClock.now
      var elapsed = Duration.zero
      AgentTabUse.shared.now = { origin.advanced(by: elapsed) }
      defer {
        AgentTabUse.shared.now = { .now }
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      let profile = store.session.selectedSpace.profileID.uuidString
      AgentTabUse.shared.recordAgentInput(in: opener.id)

      elapsed = .seconds(5.5)
      #expect(AgentTabUse.shared.isLastInputByAgent(opener.id))

      // 7 seconds later with no NSEvent (e.g. VoiceOver / Voice Control), opening a link selects it.
      elapsed = .seconds(7)
      #expect(!AgentTabUse.shared.isLastInputByAgent(opener.id))

      let accessibleChild = UUID()
      runtime.owners[accessibleChild.uuidString] = engine.windowID
      runtime.onNewTab?(
        accessibleChild.uuidString, profile, "https://example.com/voiceover-link",
        opener.id.uuidString, true)
      #expect(store.session.selectedPage?.tab.id == accessibleChild)
    }

    @Test func readOnlyCommandsSnapshotAndWaitDoNotMarkLastInputByAgent() async throws {
      let (store, opener, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      let profile = store.session.selectedSpace.profileID.uuidString

      // Read-only commands must NOT classify as page input.
      let readOnly: [AgentRequest] = [
        AgentRequest(.snapshot, [:], agent: "reader"),
        AgentRequest(.wait, ["text": "ready"], agent: "reader"),
        AgentRequest(.text, [:], agent: "reader"),
        AgentRequest(.text, ["webmcp": "list"], agent: "reader"),
        AgentRequest(.screenshot, [:], agent: "reader"),
        AgentRequest(.console, [:], agent: "reader"),
        AgentRequest(.network, [:], agent: "reader"),
      ]
      for request in readOnly {
        #expect(!request.isPageInput)
      }

      // Real page input operations MUST classify as page input.
      let inputs: [AgentRequest] = [
        AgentRequest(.click, [:], agent: "actor"),
        AgentRequest(.fill, [:], agent: "actor"),
        AgentRequest(.type, [:], agent: "actor"),
        AgentRequest(.press, [:], agent: "actor"),
        AgentRequest(.choose, [:], agent: "actor"),
        AgentRequest(.drag, [:], agent: "actor"),
        AgentRequest(.hover, [:], agent: "actor"),
        AgentRequest(.scroll, [:], agent: "actor"),
        AgentRequest(.upload, [:], agent: "actor"),
        AgentRequest(.eval, [:], agent: "actor"),
        AgentRequest(.dialog, [:], agent: "actor"),
        AgentRequest(.text, ["webmcp": "call"], agent: "actor"),
      ]
      for request in inputs {
        #expect(request.isPageInput)
      }

      // Simulating snapshot / wait marking the tab sign must leave person-opened tabs foregrounded.
      AgentTabUse.shared.mark(opener.id, by: "reader")
      #expect(!AgentTabUse.shared.isLastInputByAgent(opener.id))
      let child = UUID()
      runtime.owners[child.uuidString] = engine.windowID
      runtime.onNewTab?(
        child.uuidString, profile, "https://example.com/after-snapshot", opener.id.uuidString, true)
      #expect(store.session.selectedPage?.tab.id == child)
    }

    @Test func splitViewPersonClickClearsBothVisiblePanesBeforeSelectionChanges() async throws {
      let (store, left, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      let opened = store.session.openBlankTab(in: store.session.selectedSpaceID, foreground: false)
      let right = try #require(opened)
      runtime.owners[right.uuidString] = engine.windowID
      engine.liveTabs.insert(right)
      let didSplit = store.session.splitTabs(left.id, right, in: store.session.selectedSpaceID)
      #expect(didSplit)
      #expect(store.visiblePageIDs == [left.id, right])
      #expect(store.session.selectedPage?.tab.id == left.id)

      // Agent acted in the right pane; person clicks the right pane before selection switches.
      AgentTabUse.shared.recordAgentInput(in: right)
      #expect(AgentTabUse.shared.isLastInputByAgent(right))

      AgentTabUse.shared.recordPersonInput(in: store.visiblePageIDs)
      #expect(!AgentTabUse.shared.isLastInputByAgent(right))
      #expect(!AgentTabUse.shared.isLastInputByAgent(left.id))

      // A link opened by the person in the right pane now selects it.
      let profile = store.session.selectedSpace.profileID.uuidString
      let child = UUID()
      runtime.owners[child.uuidString] = engine.windowID
      runtime.onNewTab?(
        child.uuidString, profile, "https://example.com/split-child", right.uuidString, true)
      #expect(store.session.selectedPage?.tab.id == child)
    }

    @Test func nonContextAndFullscreenWindowsResolveAndClearAgentInput() async throws {
      let (store, tab, _, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      let root = FileManager.default.temporaryDirectory.appending(
        path: "agent-focus-host-\(UUID())")
      defer { try? FileManager.default.removeItem(at: root) }
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: AgentFocusTestRuntime()),
        workspace: try BrowserWorkspaceStore(
          file: WorkspaceFile(
            url: root.appending(path: "workspace.json"),
            legacySessionURL: root.appending(path: "session.json")),
          initialSession: store.session),
        presentation: .hiddenProbe, usesPrimaryWindow: false)

      // A non-context window (e.g. Settings/Inspector) has no visible tab IDs, yet still clears
      // the global activation guard without crashing.
      let otherWindow = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
        styleMask: [.titled], backing: .buffered, defer: false)
      #expect(host.visibleTabIDs(in: otherWindow).isEmpty)
      AgentTabUse.shared.recordAgentInput(in: tab.id)
      host.recordPersonInput(in: otherWindow)
      // Tab in another window stays agent-driven, while global guard is cleared.
      #expect(AgentTabUse.shared.isLastInputByAgent(tab.id))

      // Fullscreen page window clears its owner tab's agent input flag.
      let fullscreenTab = tab.id
      AgentTabUse.shared.recordPersonInput(in: [fullscreenTab])
      #expect(!AgentTabUse.shared.isLastInputByAgent(fullscreenTab))
    }

    @Test func agentActivationRequestIsIgnoredWhileNotificationAndPiPBackToTabStillWork()
      async throws
    {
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

    @Test func dialogInNonKeyWindowUsedByAgentStaysHiddenInsteadOfStealingFrontWindow() async throws
    {
      let (store, tab, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      let backgroundWindow = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
        styleMask: [.titled], backing: .buffered, defer: false)
      #expect(!backgroundWindow.isKeyWindow)
      runtime.hostWindows[engine.windowID] = backgroundWindow
      engine.anotherWindowIsKey = { true }

      // Simulate a slow page showing alert() >6s after agent input (only mark stays active).
      AgentTabUse.shared.mark(tab.id, by: "agent-0")
      let alert = try #require(
        JavaScriptDialogRequest(payload: [
          "id": "bg-alert-1",
          "profileID": store.session.selectedSpace.profileID.uuidString,
          "tabID": tab.id.uuidString,
          "pageURL": "https://example.com/start",
          "origin": "https://example.com",
          "dialogType": "alert",
          "message": "Background agent alert",
          "defaultPrompt": "",
        ]))
      #expect(engine.offerDialog(alert))
      #expect(store.sheet == nil)
      #expect(AgentTabUse.shared.hiddenDialog(in: tab.id)?.id == "bg-alert-1")
      #expect(AgentTabUse.shared.answerDialog(in: tab.id, accepting: true, text: nil) != nil)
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
    nonisolated(unsafe) var hostWindows: [String: NSWindow] = [:]

    override func window(forID windowID: String) -> NSWindow? { hostWindows[windowID] }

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
