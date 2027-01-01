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

    @Test func delayedTabActivationRequestIgnoredWhileAgentUsesBehindTab() async throws {
      let (store, first, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      let opened = store.session.openBlankTab(in: store.session.selectedSpaceID, foreground: false)
      let second = try #require(opened)
      runtime.owners[second.uuidString] = engine.windowID
      engine.liveTabs.insert(second)
      // Only mark (simulates >6s after input or goto/tab open without recent input).
      AgentTabUse.shared.mark(second, by: "agent-0")
      #expect(!AgentTabUse.shared.isLastInputByAgent(second))

      engine.handleTabActivationRequest(second.uuidString, hasRecentNotificationClick: false)
      #expect(store.session.selectedPage?.tab.id == first.id)
    }

    @Test func agentTabFullscreenRequestIsRejectedInsteadOfOpeningFullscreenWindow() async throws {
      let (store, tab, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      AgentTabUse.shared.recordAgentInput(in: tab.id)
      engine.receiveTabFullscreen(tab.id.uuidString, active: true)
      #expect(!store.isHTMLFullscreen)
      #expect(runtime.exitedFullscreenTabs == [tab.id.uuidString])
    }

    @Test func automaticFloatingVideoStaysOpenWhenUserLeavesEvenIfAgentOpenedTab() async throws {
      let (store, tab, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      // Agent opened/used the video tab, then David was watching it and Command-Tabbed away.
      AgentTabUse.shared.mark(tab.id, by: "agent-0")
      AgentTabUse.shared.recordAgentInput(in: tab.id)
      let playingVideo = MediaSessionState(
        playbackState: .playing, title: "Demo", hasVideo: true)
      engine.autoPictureInPicture.visiblePagesChanged(
        to: [tab.id], sessions: [tab.id: playingVideo], allowed: { _ in true })
      // User Command-Tabs away: Shaar becomes inactive and automatic PiP triggers.
      engine.isAppActive = { false }
      engine.autoPictureInPicture.visiblePagesChanged(
        to: [], sessions: [tab.id: playingVideo], allowed: { _ in true })
      #expect(engine.autoPictureInPicture.isAutomaticRequest(for: tab.id))

      engine.receivePictureInPicture(tab.id.uuidString, active: true)
      #expect(runtime.exitedPictureInPictureTabs.isEmpty)
      #expect(engine.autoPictureInPicture.openPages.contains(tab.id))
      _ = store
    }

    @Test func agentPictureInPictureRequestIsExitedWhenUserIsElsewhere() async throws {
      let (_, tab, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      engine.isAppActive = { false }
      AgentTabUse.shared.mark(tab.id, by: "agent-0")
      AgentTabUse.shared.recordAgentInput(in: tab.id)
      #expect(!engine.autoPictureInPicture.isAutomaticRequest(for: tab.id))

      engine.receivePictureInPicture(tab.id.uuidString, active: true)
      #expect(runtime.exitedPictureInPictureTabs == [tab.id.uuidString])
    }

    @Test func modalPromptsStillShowNormallyWhenTabIsVisibleInActiveKeyWindow() async throws {
      let (store, tab, runtime, engine) = try await makeFixture()
      defer {
        engine.savePromptPresenter.close()
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      let profile = store.session.selectedSpace.profileID.uuidString
      engine.isAppActive = { true }
      AgentTabUse.shared.mark(tab.id, by: "agent-0")
      AgentTabUse.shared.recordAgentInput(in: tab.id)

      // Extension install MUST still show when the user is looking at this tab in active Shaar.
      runtime.onInstallRequest?([
        "requestId": "inst-visible-1", "windowID": engine.windowID, "profileID": profile,
        "tabID": tab.id.uuidString, "type": "permissions",
        "sourceURL": "https://example.com/start",
        "id": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "name": "Test Ext", "version": "1.0",
        "permissions": ["Read your data"], "permissionsComplete": true,
      ])
      #expect(store.sheet != nil)
      #expect(runtime.declinedInstalls.isEmpty)
      store.resolveInstallation("inst-visible-1", accepted: false)
      #expect(store.sheet == nil)

      // Save password prompt MUST still show when visible in active Shaar.
      let saveVisibleID = "101"
      runtime.onSavePromptRequest?([
        "schemaVersion": 1, "kind": "savePromptRequested",
        "id": saveVisibleID, "windowID": engine.windowID, "profileID": profile,
        "tabID": tab.id.uuidString, "prompt": "password",
        "origin": "https://example.com", "pageURL": "https://example.com/start",
        "detail": "alice", "update": false,
      ])
      #expect(store.savePrompt?.id == saveVisibleID)
      #expect(runtime.ignoredSavePrompts.isEmpty)
    }

    @Test func agentModalPromptsReportClearErrorAndPreservePermissionsWhenUserIsElsewhere()
      async throws
    {
      let (store, tab, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      let profile = store.session.selectedSpace.profileID.uuidString
      engine.isAppActive = { false }
      AgentTabUse.shared.mark(tab.id, by: "agent-0")
      AgentTabUse.shared.recordAgentInput(in: tab.id)

      func expectAgentError(
        containing expected: String, trigger: @escaping @MainActor () -> Void
      ) async {
        let task = Task { @MainActor in
          try await AgentTabUse.shared.run(in: tab.id, by: "agent-0") {
            trigger()
            try await Task.sleep(for: .seconds(5))
          }
        }
        do {
          try await task.value
          Issue.record("Expected agent error containing '\(expected)'")
        } catch let error as AgentError {
          #expect(error.code == .dialogOpen)
          #expect(error.message.contains(expected))
          #expect(error.message.contains("user has to answer in Shaar"))
        } catch {
          Issue.record("Unexpected error: \(error)")
        }
      }

      let frameToken = String(repeating: "a", count: 32)
      let printID = UUID().uuidString
      await expectAgentError(containing: "printing") {
        runtime.onPrintRequest?([
          "schemaVersion": 1, "id": printID, "windowID": engine.windowID, "profileID": profile,
          "tabID": tab.id.uuidString, "frameID": frameToken, "title": "Start",
          "pageURL": "https://example.com/start", "origin": "https://example.com",
        ])
      }
      #expect(store.sheet == nil)
      #expect(runtime.declinedPrints == [printID])

      // Non-blocking sharing prompt attaches a note without aborting the agent's turn.
      let shareID = UUID().uuidString
      let shareCompleted = try await AgentTabUse.shared.run(in: tab.id, by: "agent-0") {
        runtime.onWebShareRequest?([
          "id": shareID, "windowID": engine.windowID, "profileID": profile,
          "tabID": tab.id.uuidString, "frameID": "main-frame-1",
          "userActivated": true,
          "pageURL": "https://example.com/start", "origin": "https://example.com",
          "title": "Share", "text": "Body", "url": "https://example.com",
        ])
        return true
      }
      #expect(shareCompleted)
      #expect(store.sheet == nil)
      #expect(runtime.cancelledWebShares == [shareID])
      #expect(
        AgentTabUse.shared.takeNotes(in: tab.id)
          == ["The page asks for sharing. The user has to answer in Shaar."])

      let capID = UUID().uuidString
      await expectAgentError(containing: "screen sharing") {
        runtime.onDesktopCaptureRequest?([
          "id": capID, "windowID": engine.windowID, "profileID": profile,
          "tabID": tab.id.uuidString, "frameID": frameToken,
          "pageURL": "https://example.com/start", "origin": "https://example.com",
        ])
      }
      #expect(store.sheet == nil)
      #expect(runtime.cancelledDesktopCaptures == [capID])

      await expectAgentError(containing: "HTTP sign-in") {
        runtime.onHTTPAuthRequest?([
          "id": "auth-1", "windowID": engine.windowID, "profileID": profile,
          "tabID": tab.id.uuidString, "pageURL": "https://example.com/start",
          "origin": "https://example.com", "realm": "Secret", "scheme": "Basic",
          "isProxy": false, "host": "example.com", "port": 443,
        ])
      }
      #expect(store.sheet == nil)
      #expect(runtime.rejectedHTTPAuths == ["auth-1"])

      // Non-blocking external app prompt attaches a note without aborting the agent's turn.
      let extID = "x1"
      let extCompleted = try await AgentTabUse.shared.run(in: tab.id, by: "agent-0") {
        runtime.onExternalAppRequest?([
          "id": extID, "windowID": engine.windowID, "profileID": profile,
          "tabID": tab.id.uuidString, "pageURL": "https://example.com/start",
          "origin": "https://example.com", "scheme": "mailto", "app": "Mail",
        ])
        return true
      }
      #expect(extCompleted)
      #expect(store.sheet == nil)
      #expect(runtime.declinedExternalApps == [extID])
      #expect(
        AgentTabUse.shared.takeNotes(in: tab.id)
          == ["The page asks for opening an external app. The user has to answer in Shaar."])

      await expectAgentError(containing: "device access") {
        runtime.onDeviceChooserEvent?([
          "schemaVersion": 1, "kind": "deviceChooserRequested", "id": "dev-1",
          "windowID": engine.windowID, "profileID": profile, "tabID": tab.id.uuidString,
          "transport": "usb", "pageURL": "https://example.com/start",
          "origin": "https://example.com", "options": [] as [[String: Any]], "canGrant": false,
        ])
      }
      #expect(store.sheet == nil)
      #expect(runtime.cancelledDeviceChoosers == ["dev-1"])

      await expectAgentError(containing: "installing an extension") {
        runtime.onInstallRequest?([
          "requestId": "inst-bg-1", "windowID": engine.windowID, "profileID": profile,
          "tabID": tab.id.uuidString, "type": "install",
          "sourceURL":
            "https://chromewebstore.google.com/detail/test/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
          "id": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "name": "Test Ext", "version": "1.0",
          "permissions": [], "permissionsComplete": true,
        ])
      }
      #expect(store.sheet == nil)

      // Save password stays out of the user's way with no abort and no note.
      let saveID = "102"
      let saveCompleted = try await AgentTabUse.shared.run(in: tab.id, by: "agent-0") {
        runtime.onSavePromptRequest?([
          "schemaVersion": 1, "kind": "savePromptRequested",
          "id": saveID, "windowID": engine.windowID, "profileID": profile,
          "tabID": tab.id.uuidString, "prompt": "password",
          "origin": "https://example.com", "pageURL": "https://example.com/start",
          "detail": "alice", "update": false,
        ])
        return true
      }
      #expect(saveCompleted)
      #expect(store.savePrompt == nil)
      #expect(runtime.ignoredSavePrompts == [saveID])
      #expect(AgentTabUse.shared.takeNotes(in: tab.id).isEmpty)

      // Website permissions do not abort the turn, attach a note, and wait in hiddenMediaRequests
      // until the user returns to Shaar.
      let permCompleted = try await AgentTabUse.shared.run(in: tab.id, by: "agent-0") {
        runtime.onWebsiteMediaRequest?([
          "schemaVersion": 1, "kind": "websitePermissionRequested",
          "id": "perm-1", "windowID": engine.windowID, "profileID": profile,
          "tabID": tab.id.uuidString, "frameID": frameToken,
          "pageURL": "https://example.com/start",
          "origin": "https://example.com", "permissions": ["notifications"],
        ])
        return true
      }
      #expect(permCompleted)
      #expect(store.sheet == nil)
      #expect(runtime.dismissedPermissions.isEmpty)
      #expect(
        AgentTabUse.shared.takeNotes(in: tab.id)
          == ["The page asks for site permissions. The user has to answer in Shaar."])

      engine.isAppActive = { true }
      engine.settleHiddenMediaRequests()
      #expect(store.sheet != nil)
    }

    @Test func savePromptShowsAfterSheetOrAddressPanelClosesAndWindowBecomesKey() throws {
      let center = NotificationCenter()
      let window = NSWindow(
        contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 400),
        styleMask: [.titled], backing: .buffered, defer: false)
      var isKey = false
      var orderFrontCount = 0
      let presenter = SavePromptPresenter(
        notifications: center,
        isAppActive: { true },
        isWindowVisible: { _ in true },
        isWindowKey: { _ in isKey },
        orderFront: { _ in orderFrontCount += 1 })
      defer { presenter.close() }

      let request = try #require(
        SavePromptRequest(payload: [
          "schemaVersion": 1, "kind": "savePromptRequested",
          "id": "103", "windowID": "w1",
          "profileID": UUID().uuidString, "tabID": UUID().uuidString,
          "prompt": "password", "origin": "https://example.com",
          "pageURL": "https://example.com/login", "detail": "alice", "update": false,
        ]))

      // While a sheet or address-field panel holds focus, the window is not key -> stay hidden.
      presenter.sync(
        request: request, browserWindow: window, forceOffscreen: false,
        onDecision: { _, _ in })
      #expect(orderFrontCount == 0)

      // Once the sheet or panel closes, didBecomeKeyNotification fires -> save prompt appears.
      isKey = true
      center.post(name: NSWindow.didBecomeKeyNotification, object: window)
      #expect(orderFrontCount == 1)
    }

    @Test func gotoPageAskingForNotificationsWhileUserIsElsewhereSucceedsWithNote() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      try #require(await fixture.titlesArrived())
      let context = try #require(fixture.host.contexts.values.first)
      let tab = try #require(context.store.session.selectedPage?.tab)
      let profile = context.store.session.selectedSpace.profileID.uuidString
      context.engine.isAppActive = { false }
      fixture.runtime.finishesLoading = false

      let gotoTask = Task { @MainActor in
        try await fixture.tabs.answer(
          AgentRequest(
            .goto, ["tab": .string(tab.id.uuidString), "url": "https://news.example/home"],
            agent: "reader"))
      }

      // Wait until goto starts loading the new URL, then fire a notification permission prompt.
      let started = await eventually {
        context.engine.pages[tab.id]?.loading == true
          && context.store.session.page(forTabID: tab.id)?.tab.url.absoluteString
            == "https://news.example/home"
      }
      #expect(started)

      let frameToken = String(repeating: "a", count: 32)
      fixture.runtime.onWebsiteMediaRequest?([
        "schemaVersion": 1, "kind": "websitePermissionRequested",
        "id": "goto-notif-1", "windowID": context.engine.windowID, "profileID": profile,
        "tabID": tab.id.uuidString, "frameID": frameToken,
        "pageURL": "https://news.example/home", "origin": "https://news.example",
        "permissions": ["notifications"],
      ])
      fixture.runtime.onTabChanged?(
        tab.id.uuidString, "https://news.example/home", "News", false, false, false)

      let reply = try await gotoTask.value
      #expect(reply.objectValue?["url"]?.stringValue == "https://news.example/home")
      #expect(
        reply.objectValue?["note"]?.stringValue
          == "The page asks for site permissions. The user has to answer in Shaar.")
      #expect(context.store.sheet == nil)

      // Returning to Shaar still delivers the waiting notification question to the user.
      context.engine.isAppActive = { true }
      context.engine.settleHiddenMediaRequests()
      #expect(context.store.sheet != nil)
    }

    @Test func agentChildTabInheritsLocalNetworkIsolationForFileChooserSuppression() async throws {
      let (store, opener, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      // Engine patch 0212-shaar-tabs-without-page-panels.patch cancels WebContentsImpl::RunFileChooser
      // whenever refusesLocalNetwork is set on the tab. Verify agent child tabs inherit that flag.
      engine.tabEngines[opener.id, default: .init()].refusesLocalNetwork = true
      AgentTabUse.shared.recordAgentInput(in: opener.id)

      let child = UUID()
      runtime.owners[child.uuidString] = engine.windowID
      runtime.onNewTab?(
        child.uuidString, store.session.selectedSpace.profileID.uuidString,
        "https://example.com/upload-form", opener.id.uuidString, true)
      #expect(engine.tabEngines[child]?.refusesLocalNetwork == true)
    }

    @Test func agentJavaScriptDialogStaysHiddenWhileAnotherAppIsActive() async throws {
      let (store, tab, _, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      engine.isAppActive = { false }
      engine.anotherWindowIsKey = { false }
      AgentTabUse.shared.mark(tab.id, by: "agent-0")
      let alert = try #require(
        JavaScriptDialogRequest(payload: [
          "id": "inactive-app-alert-1",
          "profileID": store.session.selectedSpace.profileID.uuidString,
          "tabID": tab.id.uuidString,
          "pageURL": "https://example.com/start",
          "origin": "https://example.com",
          "dialogType": "alert",
          "message": "Alert while another app is active",
          "defaultPrompt": "",
        ]))
      #expect(engine.offerDialog(alert))
      #expect(store.sheet == nil)
      #expect(AgentTabUse.shared.hiddenDialog(in: tab.id)?.id == "inactive-app-alert-1")
    }

    @Test func delayedNewTabFromAgentStaysBehindWhileAnotherAppIsActive() async throws {
      let (store, opener, runtime, engine) = try await makeFixture()
      defer {
        engine.suspensionTask?.cancel()
        AgentTabUse.shared.endAll()
      }
      engine.isAppActive = { false }
      let profile = store.session.selectedSpace.profileID.uuidString
      AgentTabUse.shared.mark(opener.id, by: "agent-0")
      #expect(!AgentTabUse.shared.isLastInputByAgent(opener.id))

      let child = UUID()
      runtime.owners[child.uuidString] = engine.windowID
      runtime.onNewTab?(
        child.uuidString, profile, "https://example.com/delayed-child", opener.id.uuidString, true)
      #expect(store.session.selectedPage?.tab.id == opener.id)
      #expect(AgentTabUse.shared.isLastInputByAgent(child))
    }

    @Test func pageWindowAndRecoveredWindowKeepBehindDecisions() {
      // Agent visible tab >6s after input while another app is active -> keep behind.
      #expect(
        NativeBrowserHost.shouldKeepPageWindowBehind(
          isLastInputByAgent: false, isUsedByAgent: true, isUsedBehind: false,
          isInWindowInUse: true, isAppActive: false, sourceWindowIsKey: false))
      // Agent visible tab >6s after input in non-key window while Shaar is active -> keep behind.
      #expect(
        NativeBrowserHost.shouldKeepPageWindowBehind(
          isLastInputByAgent: false, isUsedByAgent: true, isUsedBehind: false,
          isInWindowInUse: true, isAppActive: true, sourceWindowIsKey: false))
      // Human click in active key window -> comes forward.
      #expect(
        !NativeBrowserHost.shouldKeepPageWindowBehind(
          isLastInputByAgent: false, isUsedByAgent: true, isUsedBehind: false,
          isInWindowInUse: true, isAppActive: true, sourceWindowIsKey: true))
      // Recovered agent/background/inactive windows stay behind; active human windows come forward.
      #expect(
        NativeBrowserHost.shouldKeepRecoveredWindowBehind(
          isAgentOpened: true, staysBehind: false, isAppActive: true))
      #expect(
        NativeBrowserHost.shouldKeepRecoveredWindowBehind(
          isAgentOpened: false, staysBehind: true, isAppActive: true))
      #expect(
        NativeBrowserHost.shouldKeepRecoveredWindowBehind(
          isAgentOpened: false, staysBehind: false, isAppActive: false))
      #expect(
        !NativeBrowserHost.shouldKeepRecoveredWindowBehind(
          isAgentOpened: false, staysBehind: false, isAppActive: true))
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
    nonisolated(unsafe) var exitedFullscreenTabs: [String] = []
    nonisolated(unsafe) var exitedPictureInPictureTabs: [String] = []
    nonisolated(unsafe) var declinedPrints: [String] = []
    nonisolated(unsafe) var cancelledWebShares: [String] = []
    nonisolated(unsafe) var cancelledDesktopCaptures: [String] = []
    nonisolated(unsafe) var rejectedHTTPAuths: [String] = []
    nonisolated(unsafe) var declinedExternalApps: [String] = []
    nonisolated(unsafe) var cancelledDeviceChoosers: [String] = []
    nonisolated(unsafe) var dismissedPermissions: [String] = []
    nonisolated(unsafe) var ignoredSavePrompts: [String] = []
    nonisolated(unsafe) var declinedInstalls: [String] = []

    override func window(forID windowID: String) -> NSWindow? { hostWindows[windowID] }

    override func exitFullscreen(forTabID tabID: String, windowID: String, profileID: String)
      -> Bool
    {
      exitedFullscreenTabs.append(tabID)
      return true
    }

    override func resolvePrintRequestID(_ requestID: String, accepted: Bool) {
      if !accepted { declinedPrints.append(requestID) }
    }

    override func resolveWebShareRequestID(_ requestID: String, outcome: String) {
      if outcome == "cancelled" { cancelledWebShares.append(requestID) }
    }

    override func resolveDesktopCaptureRequestID(_ requestID: String, sourceID: String?) {
      if sourceID == nil { cancelledDesktopCaptures.append(requestID) }
    }

    override func resolveDesktopCaptureRequestID(
      _ requestID: String, sourceID: String?, sharesSound: Bool
    ) {
      if sourceID == nil { cancelledDesktopCaptures.append(requestID) }
    }

    override func resolveHTTPAuthRequestID(
      _ requestID: String, tabID: String, username: String?, password: String?
    ) {
      if username == nil && password == nil { rejectedHTTPAuths.append(requestID) }
    }

    override func resolveExternalAppRequestID(_ requestID: String, accepted: Bool) {
      if !accepted { declinedExternalApps.append(requestID) }
    }

    override func resolveDeviceChooserRequestID(_ requestID: String, optionID: String?) {
      if optionID == nil { cancelledDeviceChoosers.append(requestID) }
    }

    override func resolveWebsitePermissionRequestID(
      _ requestID: String, decision: String, audioDeviceID: String?, videoDeviceID: String?
    ) {
      if decision == "dismiss" { dismissedPermissions.append(requestID) }
    }

    override func resolveSavePromptRequestID(_ requestID: String, decision: String) {
      if decision == "ignore" { ignoredSavePrompts.append(requestID) }
    }

    override func resolveInstallRequestID(_ requestID: String, accepted: Bool) {
      if !accepted { declinedInstalls.append(requestID) }
    }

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
    override func enterPictureInPicture(
      inTabID tabID: String, completion: @escaping (Bool) -> Void
    ) {
      completion(true)
    }

    override func exitPictureInPicture(inTabID tabID: String) {
      exitedPictureInPictureTabs.append(tabID)
    }
  }
#endif
