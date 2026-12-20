// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import ChromiumBridge
  import Foundation
  import Testing

  @testable import ArcusisBrowser

  @Suite @MainActor
  struct AgentBrowserHostIsolationTests {
    private static func makeWorkspaceWithTwoProfiles() throws -> (
      workspace: BrowserWorkspaceStore, profileA: BrowserProfile, profileB: BrowserProfile
    ) {
      let workspace = try BrowserWorkspaceStore()
      let profiles = workspace.workspace.catalog.profiles
      let profileA = try #require(profiles.first)
      let profileB = try #require(profiles.dropFirst().first)
      return (workspace, profileA, profileB)
    }

    private static func waitForLiveTab(
      _ tabID: UUID, in controller: AgentSessionWindowController
    ) async throws {
      for _ in 0..<100 {
        if controller.engine.liveTabs.contains(tabID) { return }
        try await Task.sleep(for: .milliseconds(5))
      }
      Issue.record("Timed out waiting for tab \(tabID.uuidString) to become live")
    }

    @Test func ephemeralWindowIsolationNeverMutatesWorkspaceAndNeverStealsFocus() async throws {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let (workspace, profileA, _) = try Self.makeWorkspaceWithTwoProfiles()
      let initialWindowCount = workspace.workspace.windows.count
      let host = AgentBrowserHost(
        events: events, workspace: workspace, presentsWindows: true)
      defer {
        host.detach()
        runtime.closeAllWindows()
      }

      let summary = try host.windowsCreate(
        peerKey: AgentWindowPeerKey("peer-alpha"),
        agentDisplayName: "Code Assistant",
        profileID: profileA.id,
        permissionLevel: .ask,
        initialURL: "https://docs.example.test/start")

      #expect(workspace.workspace.windows.count == initialWindowCount)
      #expect(!summary.isPrivate)
      #expect(summary.profileID == profileA.id)

      // M4: Reusing an existing session must NOT overwrite its permission level from caller input.
      let reused = try host.windowsCreate(
        peerKey: AgentWindowPeerKey("peer-alpha"),
        agentDisplayName: "Code Assistant",
        profileID: profileA.id,
        permissionLevel: .full)
      #expect(reused.permissionLevel == .ask)

      let controller = try host.sessionController(
        peerKey: AgentWindowPeerKey("peer-alpha"), profileID: profileA.id)
      #expect(!controller.store.isPrivate)
      #expect(controller.window.accessibilityIdentifier() == "agent.session.window")
      #expect(controller.window.isReleasedWhenClosed == false)
      #expect(controller.window.collectionBehavior.contains(.fullScreenNone))
      #expect(!controller.window.collectionBehavior.contains(.fullScreenPrimary))

      // Verify orderFront was used instead of makeKeyAndOrderFront.
      let trackingWindow = try #require(controller.window as? FocusTrackingTestWindow)
      #expect(trackingWindow.orderFrontCount >= 1)
      #expect(trackingWindow.makeKeyAndOrderFrontCount == 0)

      // C2: Tab activation requests from a page must NOT steal key focus.
      let tabID = try #require(controller.store.session.selectedSpace.selectedTabID)
      try await Self.waitForLiveTab(tabID, in: controller)
      runtime.onTabActivationRequest?(tabID.uuidString, "page")
      #expect(trackingWindow.makeKeyAndOrderFrontCount == 0)

      // Verify AX sibling ordering places agent banner before Chromium page container.
      let axChildren = controller.mountedHostView.accessibilityChildren() as? [NSView]
      #expect(axChildren?.first === controller.mountedHostView.bannerHosting)
    }

    @Test func zeroCrossProfileTabAccessAndUUIDCaseNormalization() async throws {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let (workspace, profileA, profileB) = try Self.makeWorkspaceWithTwoProfiles()
      let host = AgentBrowserHost(
        events: events, workspace: workspace, presentsWindows: false)
      defer {
        host.detach()
        runtime.closeAllWindows()
      }

      let peer = AgentWindowPeerKey("peer-iso")
      _ = try host.windowsCreate(
        peerKey: peer, agentDisplayName: "Agent A", profileID: profileA.id,
        initialURL: "https://a.example.test/")
      _ = try host.windowsCreate(
        peerKey: peer, agentDisplayName: "Agent B", profileID: profileB.id,
        initialURL: "https://b.example.test/")

      let controllerA = try host.sessionController(peerKey: peer, profileID: profileA.id)
      let controllerB = try host.sessionController(peerKey: peer, profileID: profileB.id)
      let pageA = try host.pageController(
        peerKey: peer, profileIDString: profileA.id.uuidString.lowercased())
      let pageB = try host.pageController(
        peerKey: peer, profileIDString: profileB.id.uuidString.uppercased())

      let tabA = try #require(try pageA.tabs().first?.tabID)
      let tabB = try #require(try pageB.tabs().first?.tabID)
      try await Self.waitForLiveTab(tabA, in: controllerA)
      try await Self.waitForLiveTab(tabB, in: controllerB)

      runtime.tabProfiles[tabA.uuidString] = profileA.id.uuidString.lowercased()
      _ = try pageA.verifyTabOwnership(tabA)

      do {
        _ = try pageA.verifyTabOwnership(tabB)
        Issue.record("Expected cross-profile access denial for Profile B tab")
      } catch let error as AgentControlError {
        #expect(error.code == "cross_profile_access_denied")
        #expect(error.exitCode == 5)
      }

      do {
        try pageA.close(tabID: tabB, force: true, confirmed: true)
        Issue.record("Expected cross-profile close denial")
      } catch let error as AgentControlError {
        #expect(error.code == "cross_profile_access_denied")
      }
    }

    @Test func statusExposesOnlyAvailabilityAndCapabilityWithoutLeakingProfilesOrWindows() throws {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let (workspace, profileA, _) = try Self.makeWorkspaceWithTwoProfiles()
      let nativeHost = NativeBrowserHost(
        events: events, workspace: workspace, presentation: .hiddenProbe, usesPrimaryWindow: false)
      defer {
        nativeHost.detach()
        runtime.closeAllWindows()
      }
      try nativeHost.restore()

      nativeHost.perform(.newPrivateWindow)
      #expect(nativeHost.privateWindowOwners.count == 1)

      let agentHost = try #require(nativeHost.agentHost)
      _ = try agentHost.windowsCreate(
        peerKey: AgentWindowPeerKey("peer-status"),
        agentDisplayName: "Inspector",
        profileID: profileA.id)

      let status = agentHost.status()
      #expect(status.available)
      #expect(status.protocolVersion == 1)
      #expect(!status.supportsTrustedAutomation)
      #expect(status.minimumTrustedAutomationABIMinor == 28)

      // Verify encoded JSON contains no profile IDs, window counts, or cross-peer sessions (H6).
      let encoded = try JSONEncoder().encode(status)
      let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
      #expect(
        Set(json.keys) == [
          "available", "protocolVersion", "supportsTrustedAutomation",
          "minimumTrustedAutomationABIMinor",
        ])
    }

    @Test func profileDeletionRevokesSessionDrainsEngineThenClosesAndBlocksNewSessions()
      async throws
    {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let (workspace, profileA, profileB) = try Self.makeWorkspaceWithTwoProfiles()
      let host = AgentBrowserHost(
        events: events, workspace: workspace, presentsWindows: false)
      defer {
        host.detach()
        runtime.closeAllWindows()
      }

      let peer = AgentWindowPeerKey("peer-del")
      _ = try host.windowsCreate(
        peerKey: peer, agentDisplayName: "Runner", profileID: profileA.id,
        initialURL: "https://a.example.test/")
      _ = try host.windowsCreate(
        peerKey: peer, agentDisplayName: "Runner", profileID: profileB.id,
        initialURL: "https://b.example.test/")

      let controllerA = try host.sessionController(peerKey: peer, profileID: profileA.id)
      let tabA = try #require(controllerA.store.session.selectedSpace.selectedTabID)
      try await Self.waitForLiveTab(tabA, in: controllerA)
      let windowIDA = controllerA.windowID

      await host.prepareForProfileDeletion(profileA.id)

      #expect(controllerA.isRevoked)
      #expect(controllerA.isClosed)
      #expect(controllerA.stopReason == .profileDeleted)
      // H5: Tab discard happened BEFORE the window closed.
      #expect(runtime.discardedTabIDs.contains(tabA.uuidString))
      #expect(runtime.closedWindowIDs.contains(windowIDA))
      #expect(host.deletingProfileIDs.contains(profileA.id))
      #expect(host.activeSessionCount == 1)

      do {
        _ = try host.windowsCreate(
          peerKey: peer, agentDisplayName: "Runner", profileID: profileA.id)
        Issue.record("Expected profileDeleting error while deletion barrier is active")
      } catch let error as AgentControlError {
        #expect(error.code == "profile_deleting")
        #expect(error.exitCode == 4)
      }

      let controllerB = try host.sessionController(peerKey: peer, profileID: profileB.id)
      #expect(!controllerB.isRevoked)

      host.finishProfileDeletion(profileA.id, deleted: false)
      #expect(!host.deletingProfileIDs.contains(profileA.id))
      _ = try host.windowsCreate(
        peerKey: peer, agentDisplayName: "Runner", profileID: profileA.id)
      #expect(host.activeSessionCount == 2)
    }

    @Test func spacelessProfileCanOpenEphemeralAgentWindow() throws {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let workspace = try BrowserWorkspaceStore()
      let spaceless = BrowserProfile(name: "Spaceless Agent Profile", tint: .forest, symbol: "cpu")
      _ = try workspace.createProfile(spaceless, assigningSpace: nil)
      #expect(
        !workspace.workspace.catalog.spaces.contains(where: { $0.profileID == spaceless.id }))

      let host = AgentBrowserHost(
        events: events, workspace: workspace, presentsWindows: false)
      defer {
        host.detach()
        runtime.closeAllWindows()
      }

      let summary = try host.windowsCreate(
        peerKey: AgentWindowPeerKey("peer-spaceless"),
        agentDisplayName: "Agent",
        profileID: spaceless.id,
        initialURL: "https://spaceless.example.test/")
      #expect(summary.profileID == spaceless.id)
      #expect(summary.profileName == "Spaceless Agent Profile")
      #expect(!summary.isPrivate)
    }

    @Test func htmlFullscreenPopupContainmentAndAutoDismissedDialogsWorkSafely() async throws {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let (workspace, profileA, profileB) = try Self.makeWorkspaceWithTwoProfiles()
      let host = AgentBrowserHost(
        events: events, workspace: workspace, presentsWindows: false)
      defer {
        host.detach()
        runtime.closeAllWindows()
      }

      let peer = AgentWindowPeerKey("peer-sec")
      _ = try host.windowsCreate(
        peerKey: peer, agentDisplayName: "Guard", profileID: profileA.id,
        initialURL: "https://page.example.test/")
      let controller = try host.sessionController(peerKey: peer, profileID: profileA.id)
      let tabID = try #require(controller.store.session.selectedSpace.selectedTabID)
      try await Self.waitForLiveTab(tabID, in: controller)

      // Attempting HTML fullscreen must immediately exit fullscreen so Stop stays visible.
      controller.store.receiveHTMLFullscreen(tabID, active: true)
      #expect(!controller.store.isHTMLFullscreen)
      #expect(runtime.exitedFullscreenTabs.contains(tabID.uuidString))

      // C2: Popup window escape (window.open(..., "popup,noopener")) is blocked when no normal
      // user window owns that profile.
      #expect(
        host.shouldBlockWindowRequest(
          profileID: profileA.id.uuidString, type: "popup", userGesture: true,
          activeUserProfileID: profileB.id))

      // C2: Popup window escape is blocked during/right after an agent interaction EVEN when
      // a normal user window is active on the same profile.
      host.beginInteraction(profileID: profileA.id)
      #expect(
        host.shouldBlockWindowRequest(
          profileID: profileA.id.uuidString, type: "popup", userGesture: true,
          activeUserProfileID: profileA.id))
      host.endInteraction(profileID: profileA.id)
      #expect(
        host.shouldBlockWindowRequest(
          profileID: profileA.id.uuidString, type: "popup", userGesture: true,
          activeUserProfileID: profileA.id))

      // C2: Cross-profile popup tab opened by agent tab is discarded on next main-queue turn.
      let rogueTabID = UUID().uuidString
      runtime.tabWindows[rogueTabID] = "OTHER-WINDOW"
      runtime.tabProfiles[rogueTabID] = profileB.id.uuidString
      let handled = host.handleNewTabWillAdopt(
        tabID: rogueTabID, profileID: profileB.id.uuidString, openerID: tabID.uuidString)
      #expect(handled)

      // C2: Same-window popup with blocked URL scheme is discarded on next main-queue turn.
      let badSchemeTabID = UUID().uuidString
      runtime.tabWindows[badSchemeTabID] = controller.windowID
      runtime.tabProfiles[badSchemeTabID] = profileA.id.uuidString
      let allowedBadURL = controller.enforcePopupContainment(
        tabID: badSchemeTabID, profileID: profileA.id.uuidString,
        targetWindowID: controller.windowID, urlString: "chrome://settings")
      #expect(!allowedBadURL)
      try await Task.sleep(for: .milliseconds(15))
      #expect(runtime.discardedTabIDs.contains(rogueTabID))
      #expect(runtime.discardedTabIDs.contains(badSchemeTabID))

      // H4: JS dialog, print, HTTP auth, and external-app prompts auto-dismiss without deadlocking.
      let jsID = "js-dialog-1"
      runtime.onJavaScriptDialogRequest?([
        "id": jsID, "windowID": controller.windowID, "tabID": tabID.uuidString,
        "profileID": profileA.id.uuidString, "dialogType": "alert", "message": "hi",
      ])
      #expect(runtime.resolvedJavaScriptDialogIDs.contains(jsID))

      let printID = "print-1"
      runtime.onPrintRequest?([
        "id": printID, "windowID": controller.windowID, "tabID": tabID.uuidString,
        "profileID": profileA.id.uuidString,
      ])
      #expect(runtime.resolvedPrintIDs.contains(printID))

      let authID = "auth-1"
      runtime.onHTTPAuthRequest?([
        "id": authID, "windowID": controller.windowID, "tabID": tabID.uuidString,
        "profileID": profileA.id.uuidString,
      ])
      #expect(runtime.rejectedHTTPAuthIDs.contains(authID))

      let extID = "ext-1"
      runtime.onExternalAppRequest?([
        "id": extID, "windowID": controller.windowID, "tabID": tabID.uuidString,
        "profileID": profileA.id.uuidString,
      ])
      #expect(runtime.resolvedExternalAppIDs.contains(extID))
    }

    @Test func weakSessionRefPreventsUAFAndStopCancelsInFlightOperations() async throws {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let (_, profileA, _) = try Self.makeWorkspaceWithTwoProfiles()

      var page: AgentPageController?
      do {
        let controller = try AgentSessionWindowController(
          events: events, peerKey: AgentWindowPeerKey("peer-weak"),
          agentDisplayName: "Ephemeral", profile: profileA,
          initialURL: URL(string: "https://weak.example.test/"), presentsWindows: false)
        let tabID = try #require(controller.store.session.selectedSpace.selectedTabID)
        try await Self.waitForLiveTab(tabID, in: controller)
        let activePage = AgentPageController(session: controller, isProfileDeleting: { _ in false })
        page = activePage

        // Start a long wait, then stop() the session — the in-flight wait must cancel immediately.
        let waitTask = Task {
          try await activePage.wait(
            tabID: tabID, condition: .urlContains("never-matches"), timeoutMs: 30_000,
            pollIntervalMs: 50)
        }
        try await Task.sleep(for: .milliseconds(25))
        controller.stop(reason: .userStopped)

        do {
          _ = try await waitTask.value
          Issue.record("Expected cancellation/windowUnavailable after stop()")
        } catch let error as AgentControlError {
          #expect(error.code == "window_unavailable")
        }
      }

      // After controller deallocates, weak session reference returns windowUnavailable (no UAF!).
      let detachedPage = try #require(page)
      #expect(detachedPage.session == nil)
      do {
        _ = try detachedPage.tabs()
        Issue.record("Expected windowUnavailable after session deallocation")
      } catch let error as AgentControlError {
        #expect(error.code == "window_unavailable")
      }
      runtime.closeAllWindows()
    }

    @Test func phase1DomFallbackTrustedABI28UploadBackendNodeIDAndSecurityGates() async throws {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let (workspace, profileA, _) = try Self.makeWorkspaceWithTwoProfiles()

      let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("agent-test-files-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }
      runtime.downloadsDir = tempDir

      let uploadFile = tempDir.appendingPathComponent("sample.txt")
      try Data("sample".utf8).write(to: uploadFile)

      let host = AgentBrowserHost(
        events: events, workspace: workspace, presentsWindows: false)
      defer {
        host.detach()
        runtime.closeAllWindows()
      }

      let peer = AgentWindowPeerKey("peer-ops")
      _ = try host.windowsCreate(
        peerKey: peer, agentDisplayName: "Worker", profileID: profileA.id,
        permissionLevel: .full, initialURL: "https://form.example.test/")
      let controller = try host.sessionController(peerKey: peer, profileID: profileA.id)
      let page = try host.pageController(peerKey: peer, profileID: profileA.id)
      let tabID = try #require(controller.store.session.selectedSpace.selectedTabID)
      try await Self.waitForLiveTab(tabID, in: controller)

      let snap = try await page.snapshot(tabID: tabID)
      #expect(snap.documentSequence == 1)
      #expect(snap.snapshotGeneration == 1)
      #expect(snap.refs.count == 2)
      #expect(snap.untrustedContent.nonce.count == 32)
      #expect(snap.untrustedContent.wrapped.contains("[REDACTED:sensitive]"))

      // Non-sensitive fill works via guarded dom_fallback on ABI < 28.
      let fillResult = try await page.fill(tabID: tabID, ref: "@e1", value: "hello", submit: true)
      #expect(fillResult.inputMode == .domFallback)
      #expect(!fillResult.trustedEngineInputAvailable)

      // When caller disallows dom_fallback on ABI < 28, unsupportedEngineCapability is returned.
      do {
        _ = try await page.click(tabID: tabID, ref: "@e1", allowDomFallback: false)
        Issue.record("Expected unsupportedEngineCapability when fallback is disabled on ABI < 28")
      } catch let error as AgentControlError {
        #expect(error.code == "unsupported_engine_capability")
        #expect(error.exitCode == 10)
        #expect(error.errorDescription?.contains("28") == true)
      }

      // C4: Sensitive field click, fill, and press are ALL refused with exit code 6.
      for actionName in ["click", "fill", "press"] {
        do {
          switch actionName {
          case "click": _ = try await page.click(tabID: tabID, ref: "@e2")
          case "fill": _ = try await page.fill(tabID: tabID, ref: "@e2", value: "s3cr3t")
          default: _ = try await page.press(tabID: tabID, key: "Enter", ref: "@e2")
          }
          Issue.record("Expected sensitiveFieldRefused on @e2 for \(actionName)")
        } catch let error as AgentControlError {
          #expect(error.code == "sensitive_field_refused")
          #expect(error.exitCode == 6)
        }
      }

      // C4: Untargeted press is refused when document.activeElement is sensitive.
      runtime.activeElementSensitive = true
      do {
        _ = try await page.press(tabID: tabID, key: "a")
        Issue.record("Expected sensitiveFieldRefused when activeElement is sensitive")
      } catch let error as AgentControlError {
        #expect(error.code == "sensitive_field_refused")
        #expect(error.exitCode == 6)
      }
      runtime.activeElementSensitive = false

      // Upload strictly returns unsupportedEngineCapability on ABI < 28.
      do {
        _ = try await page.upload(tabID: tabID, ref: "@e1", filePaths: [uploadFile.path])
        Issue.record("Expected unsupportedEngineCapability for upload on ABI < 28")
      } catch let error as AgentControlError {
        #expect(error.code == "unsupported_engine_capability")
        #expect(error.exitCode == 10)
        #expect(error.errorDescription?.contains("28") == true)
      }

      // Active consent sheet blocks ALL input operations.
      controller.externalConsentSheetActive = true
      do {
        _ = try await page.click(tabID: tabID, ref: "@e1")
        Issue.record("Expected consentSheetActive while sheet is open")
      } catch let error as AgentControlError {
        #expect(error.code == "consent_sheet_active")
        #expect(error.exitCode == 7)
      }
      controller.externalConsentSheetActive = false

      // Screenshot validates PNG magic and refuses captureBeyondViewport when unverified.
      let shot = try await page.screenshot(tabID: tabID, captureBeyondViewport: false)
      #expect(shot.pngData.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
      #expect(shot.maskedSensitiveFields == 1)

      do {
        _ = try await page.screenshot(tabID: tabID, captureBeyondViewport: true)
        Issue.record("Expected screenshotMaskUnverified when fullPageVerified is false")
      } catch let error as AgentControlError {
        #expect(error.code == "screenshot_mask_unverified")
        #expect(error.exitCode == 6)
      }

      // Dangerous download is refused by downloadGet.
      let dangerousID = UUID().uuidString
      controller.engine.downloads.changed(
        [
          "id": dangerousID, "filename": "payload.dmg", "path": uploadFile.path,
          "url": "https://form.example.test/payload.dmg", "state": "finished",
          "paused": false, "dangerous": true, "offTheRecord": false,
          "received": 128.0, "total": 128.0, "startTime": 1.0,
        ], profileID: profileA.id)
      do {
        _ = try page.downloadGet(id: dangerousID)
        Issue.record("Expected dangerousDownloadRefused for dangerous download")
      } catch let error as AgentControlError {
        #expect(error.code == "dangerous_download_refused")
        #expect(error.exitCode == 6)
      }

      // M3: Download outside profile downloads folder gets nil path even without copyTo.
      let escapedID = UUID().uuidString
      controller.engine.downloads.changed(
        [
          "id": escapedID, "filename": "hosts", "path": "/etc/hosts",
          "url": "https://form.example.test/hosts", "state": "finished",
          "paused": false, "dangerous": false, "offTheRecord": false,
          "received": 12.0, "total": 12.0, "startTime": 2.0,
        ], profileID: profileA.id)
      let escapedDetail = try page.downloadGet(id: escapedID)
      #expect(escapedDetail.path == nil)

      // Non-agent-owned tab cannot be closed without force + confirmed.
      controller.forgetAgentOwnedTab(tabID)
      do {
        try page.close(tabID: tabID, force: false, confirmed: false)
        Issue.record("Expected tabNotOwnedByAgent refusal")
      } catch let error as AgentControlError {
        #expect(error.code == "tab_not_owned_by_agent")
        #expect(error.exitCode == 5)
      }

      // Trusted ABI >= 28 driver dispatches click, press, and upload with backendNodeId (H7).
      let trustedDriver = MockTrustedAutomationDriver()
      let trustedHost = AgentBrowserHost(
        events: events, workspace: workspace, presentsWindows: false,
        automationDriver: trustedDriver)
      defer { trustedHost.detach() }
      _ = try trustedHost.windowsCreate(
        peerKey: AgentWindowPeerKey("peer-abi28"), agentDisplayName: "Trusted",
        profileID: profileA.id, initialURL: "https://form.example.test/")
      let trustedController = try trustedHost.sessionController(
        peerKey: AgentWindowPeerKey("peer-abi28"), profileID: profileA.id)
      let trustedPage = try trustedHost.pageController(
        peerKey: AgentWindowPeerKey("peer-abi28"), profileID: profileA.id)
      let trustedTab = try #require(try trustedPage.tabs().first?.tabID)
      try await Self.waitForLiveTab(trustedTab, in: trustedController)
      _ = try await trustedPage.snapshot(tabID: trustedTab)
      let trustedClick = try await trustedPage.click(tabID: trustedTab, ref: "@e1")
      #expect(trustedClick.inputMode == .trustedEngine)
      #expect(trustedClick.trustedEngineInputAvailable)
      let trustedPress = try await trustedPage.press(tabID: trustedTab, key: "Enter", ref: "@e1")
      #expect(trustedPress.inputMode == .trustedEngine)
      let trustedUpload = try await trustedPage.upload(
        tabID: trustedTab, ref: "@e1", filePaths: [uploadFile.path])
      #expect(trustedUpload.inputMode == .trustedEngine)
      #expect(trustedDriver.methodsCalled.contains("Input.dispatchMouseEvent"))
      #expect(trustedDriver.methodsCalled.contains("Input.dispatchKeyEvent"))
      #expect(trustedDriver.methodsCalled.contains("DOM.setFileInputFiles"))
      #expect(trustedDriver.lastUploadBackendNodeId == 4242)
      #expect(trustedDriver.lastUploadHadRefKey == false)
      // H7 #2: DOM.describeNode must be routed through inspectorCall, not developerCall.
      #expect(runtime.inspectorMethodsCalled.contains("DOM.describeNode"))
      #expect(runtime.inspectorMethodsCalled.contains("Runtime.evaluate"))
      #expect(runtime.inspectorMethodsCalled.contains("Runtime.releaseObject"))
      #expect(!runtime.developerMethodsCalled.contains("DOM.describeNode"))
    }

    @Test func runtimeAutomationDriverDispatchesViaObjCSelectorsWithoutProtocolConformance()
      async throws
    {
      let selectorOnlyTarget = SelectorOnlyAutomationTarget()
      let driver = RuntimeAgentAutomationDriver(target: selectorOnlyTarget)
      #expect(driver.supportsTrustedAutomation)

      let reply = try await driver.automationCall(
        "Input.dispatchMouseEvent", params: ["type": "mousePressed", "x": 10, "y": 20],
        tabID: "TAB-1", profileID: "PROF-1", windowID: "WIN-1")
      #expect(reply["ok"] as? Bool == true)
      #expect(selectorOnlyTarget.calledMethod == "Input.dispatchMouseEvent")
      #expect(selectorOnlyTarget.calledTabID == "TAB-1")

      // Unsupported target (no selectors) returns false and throws unsupportedEngineCapability.
      let plainTarget = NSObject()
      let unsupportedDriver = RuntimeAgentAutomationDriver(target: plainTarget)
      #expect(!unsupportedDriver.supportsTrustedAutomation)
      do {
        _ = try await unsupportedDriver.automationCall(
          "Input.insertText", params: ["text": "hi"],
          tabID: "TAB-1", profileID: "PROF-1", windowID: "WIN-1")
        Issue.record("Expected unsupportedEngineCapability for plain NSObject")
      } catch let error as AgentControlError {
        #expect(error.code == "unsupported_engine_capability")
        #expect(error.exitCode == 10)
      }
    }

    @Test func pressRejectsAllCommandMetaChordVariantsAndForwardsAllowedModifiers() async throws {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let (workspace, profileA, _) = try Self.makeWorkspaceWithTwoProfiles()
      let trustedDriver = MockTrustedAutomationDriver()
      let host = AgentBrowserHost(
        events: events, workspace: workspace, presentsWindows: false,
        automationDriver: trustedDriver)
      defer {
        host.detach()
        runtime.closeAllWindows()
      }

      let peer = AgentWindowPeerKey("peer-keys")
      _ = try host.windowsCreate(
        peerKey: peer, agentDisplayName: "Keys", profileID: profileA.id,
        initialURL: "https://form.example.test/")
      let controller = try host.sessionController(peerKey: peer, profileID: profileA.id)
      let page = try host.pageController(peerKey: peer, profileID: profileA.id)
      let tabID = try #require(controller.store.session.selectedSpace.selectedTabID)
      try await Self.waitForLiveTab(tabID, in: controller)

      let forbiddenKeys = [
        "Meta", "MetaLeft", "MetaRight", "Cmd", "Command", "OS", "OSLeft", "OSRight",
        "Super", "Win", "ControlOrMeta", "CmdOrCtrl", "⌘",
        "CommandOrControl", "CommandOrCtrl", "CmdOrControl", "ControlOrCommand", "CtrlOrCmd",
        "MetaOrControl", "MetaOrCtrl", "SuperLeft", "SuperRight", "WinLeft", "WinRight",
        "CmdLeft", "CmdRight", "CommandLeft", "CommandRight", "LeftMeta", "RightMeta",
        "Windows", "LMeta", "RMeta", "LCmd", "RCmd", "MetaKey", "CommandKey",
        "\u{E03D}", "\u{E053}", "\u{E03D}+a", "Shift+\u{E053}",
        "Shift+Meta", "Control+Cmd", "Meta-w", "Cmd-q", "Shift+⌘", "ControlOrMeta+a",
        "CmdOrCtrl-v", "Super+l", "Win-r",
        "Meta_w", "Cmd,q", "Super l", "CommandOrControl_a", "Win,r",
        // NFKC and zero-width / invisible obfuscations of Command/Meta and chords.
        "M\u{200B}e\u{00AD}t\u{2060}a", "C\u{E0100}m\u{180E}d", "Ｍｅｔａ", "Ｃｍｄ＋ｑ",
        "Shift\u{FF0B}Tab", "  ", "\u{200B}",
        // Non-command chords in `key` are also rejected; use `--modifiers` instead.
        "Shift+Tab", "Control-c", "Alt_x", "Ctrl,a", "Shift Tab",
      ]
      for badKey in forbiddenKeys {
        do {
          _ = try await page.press(tabID: tabID, key: badKey)
          Issue.record("Expected invalidArgument for forbidden key '\(badKey)'")
        } catch let error as AgentControlError {
          #expect(error.code == "invalid_argument")
        }
      }

      for badMod in [
        "Meta", "Cmd", "OSLeft", "Super", "Win", "ControlOrMeta", "⌘",
        "CommandOrControl", "CommandOrCtrl", "CmdOrControl", "ControlOrCommand", "CtrlOrCmd",
        "MetaOrControl", "MetaOrCtrl", "SuperLeft", "WinRight", "LeftMeta", "Windows",
        "LMeta", "RCmd", "MetaKey", "CommandKey", "\u{E03D}", "\u{E053}",
        "Shift_Meta", "Alt,Cmd", "Ctrl Super",
        "M\u{200B}eta", "Ｍｅｔａ", "C\u{E0100}md", "\u{200B}",
      ] {
        do {
          _ = try await page.press(tabID: tabID, key: "a", modifiers: [badMod])
          Issue.record("Expected invalidArgument for forbidden modifier '\(badMod)'")
        } catch let error as AgentControlError {
          #expect(error.code == "invalid_argument")
        }
      }

      // Single-character punctuation keys and literal spacebar `" "` still succeed.
      for singleKey in [" ", "+", "-", "_", ","] {
        _ = try await page.press(tabID: tabID, key: singleKey)
      }
      #expect(trustedDriver.dispatchedKeys.contains(" "))
      // Allowed non-command modifiers (Shift=8 | Alt=1 => 9) are forwarded to Input.dispatchKeyEvent.
      _ = try await page.press(tabID: tabID, key: "Tab", modifiers: ["Shift", "Alt"])
      #expect(trustedDriver.lastKeyEventModifiers == 9)

      // Engine 69 ABI 28 contract: Enter includes windowsVirtualKeyCode=13 & text="\r" on keyDown.
      _ = try await page.press(tabID: tabID, key: "Enter")
      #expect(trustedDriver.lastKeyDownParams?["key"] as? String == "Enter")
      #expect(trustedDriver.lastKeyDownParams?["windowsVirtualKeyCode"] as? Int == 13)
      #expect(trustedDriver.lastKeyDownParams?["text"] as? String == "\r")
      #expect(trustedDriver.lastKeyUpParams?["windowsVirtualKeyCode"] as? Int == 13)

      // Engine 69 ABI 28 contract: fill(value: "") skips Input.insertText, fill(submit: true)
      // includes Enter key metadata, and fill > 65536 UTF-8 bytes fails cleanly.
      _ = try await page.snapshot(tabID: tabID)
      let insertCountBeforeEmpty = trustedDriver.insertTextCallCount
      _ = try await page.fill(tabID: tabID, ref: "@e1", value: "", submit: true)
      #expect(trustedDriver.insertTextCallCount == insertCountBeforeEmpty)
      #expect(trustedDriver.lastKeyDownParams?["windowsVirtualKeyCode"] as? Int == 13)
      #expect(trustedDriver.lastKeyDownParams?["text"] as? String == "\r")

      do {
        let oversized = String(repeating: "a", count: AgentPageController.maxFillValueUTF8Bytes + 1)
        _ = try await page.fill(tabID: tabID, ref: "@e1", value: oversized)
        Issue.record("Expected invalidArgument for oversized fill value")
      } catch let error as AgentControlError {
        #expect(error.code == "invalid_argument")
      }
    }

    @Test func cancelledScreenshotAndUploadStillRunUncancelledCleanupAndSanitizeJSExceptions()
      async throws
    {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let (workspace, profileA, _) = try Self.makeWorkspaceWithTwoProfiles()
      let trustedDriver = MockTrustedAutomationDriver()
      let host = AgentBrowserHost(
        events: events, workspace: workspace, presentsWindows: false,
        automationDriver: trustedDriver)
      defer {
        host.detach()
        runtime.closeAllWindows()
      }

      let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("agent-cancel-cleanup-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }
      let uploadFile = tempDir.appendingPathComponent("doc.txt")
      try Data("payload".utf8).write(to: uploadFile)

      let peer = AgentWindowPeerKey("peer-cleanup")
      _ = try host.windowsCreate(
        peerKey: peer, agentDisplayName: "Cleaner", profileID: profileA.id,
        initialURL: "https://form.example.test/")
      let controller = try host.sessionController(peerKey: peer, profileID: profileA.id)
      let page = try host.pageController(peerKey: peer, profileID: profileA.id)
      let tabID = try #require(controller.store.session.selectedSpace.selectedTabID)
      try await Self.waitForLiveTab(tabID, in: controller)
      _ = try await page.snapshot(tabID: tabID)

      // 1. Cancelled screenshot must STILL invoke screenshotMaskRemoveScript on the open tab.
      runtime.delayCaptureScreenshot = true
      let shotTask = Task {
        try await page.screenshot(tabID: tabID, captureBeyondViewport: false)
      }
      try await Task.sleep(for: .milliseconds(20))
      shotTask.cancel()
      _ = try? await shotTask.value
      #expect(runtime.maskRemovalCount >= 1)
      runtime.delayCaptureScreenshot = false

      // 2. Cancelled upload during DOM.describeNode must STILL invoke Runtime.releaseObject.
      runtime.delayDescribeNode = true
      let releaseCountBefore = runtime.inspectorMethodsCalled.filter {
        $0 == "Runtime.releaseObject"
      }.count
      let uploadTask = Task {
        try await page.upload(tabID: tabID, ref: "@e1", filePaths: [uploadFile.path])
      }
      try await Task.sleep(for: .milliseconds(20))
      uploadTask.cancel()
      _ = try? await uploadTask.value
      let releaseCountAfter = runtime.inspectorMethodsCalled.filter {
        $0 == "Runtime.releaseObject"
      }.count
      #expect(releaseCountAfter > releaseCountBefore)
      runtime.delayDescribeNode = false

      // 3. Raw JS exception text from untrusted page must never leak in AgentControlError.
      runtime.injectScriptException = "SECRET_EXFIL_PAYLOAD_9999"
      do {
        _ = try await page.snapshot(tabID: tabID)
        Issue.record("Expected runtimeFailure on JS exception")
      } catch let error as AgentControlError {
        #expect(error.code == "runtime_failure")
        #expect(error.errorDescription?.contains("SECRET_EXFIL_PAYLOAD_9999") == false)
      }
      runtime.injectScriptException = nil

      // 4. Failure inside screenshotMaskApplyScript STILL invokes removeScreenshotMask.
      let removalBeforeApplyFailure = runtime.maskRemovalCount
      runtime.failMaskApplyOnce = true
      do {
        _ = try await page.screenshot(tabID: tabID, captureBeyondViewport: false)
        Issue.record("Expected failure when screenshotMaskApplyScript throws")
      } catch let error as AgentControlError {
        #expect(error.code == "runtime_failure")
      }
      #expect(runtime.maskRemovalCount > removalBeforeApplyFailure)

      // 5. Dropped Chromium callbacks during removeScreenshotMask / releaseInspectorObject time out
      // without deadlocking TabOperationQueue. Refresh snapshot after step 3's failed snapshot.
      _ = try await page.snapshot(tabID: tabID)
      page.teardownCallbackTimeout = .milliseconds(50)
      runtime.dropMaskRemoveCallback = true
      let shotAfterDrop = try await page.screenshot(tabID: tabID, captureBeyondViewport: false)
      #expect(shotAfterDrop.pngData.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
      runtime.dropMaskRemoveCallback = false

      runtime.dropReleaseObjectCallback = true
      let uploadAfterDrop = try await page.upload(
        tabID: tabID, ref: "@e1", filePaths: [uploadFile.path])
      #expect(uploadAfterDrop.inputMode == .trustedEngine)
      runtime.dropReleaseObjectCallback = false

      // Subsequent operation on the same tab must NOT deadlock on TabOperationQueue.
      let postTimeoutSnap = try await page.snapshot(tabID: tabID)
      #expect(postTimeoutSnap.refs.count == 2)

      // 6. Form-context TOCTOU mutation between snapshot and probe throws staleRef.
      runtime.probeFormMethodOverride = "post"
      do {
        _ = try await page.click(tabID: tabID, ref: "@e1")
        Issue.record("Expected staleRef when probe reports mutated formMethod")
      } catch let error as AgentControlError {
        #expect(error.code == "stale_ref")
        #expect(error.exitCode == 8)
        #expect(error.errorDescription?.contains("form or dialog context") == true)
      }
      runtime.probeFormMethodOverride = nil
    }

    @Test func verifiedSessionAntiOracleStopSessionsAndWindowGuardsWorkSynchronously() async throws
    {
      let runtime = AgentIsolationTestRuntime()
      let events = BrowserRuntimeEvents(runtime: runtime)
      let (workspace, profileA, profileB) = try Self.makeWorkspaceWithTwoProfiles()
      let host = AgentBrowserHost(
        events: events, workspace: workspace, presentsWindows: false)
      defer {
        host.detach()
        runtime.closeAllWindows()
      }

      let peerA = AgentWindowPeerKey("peer-a")
      let peerB = AgentWindowPeerKey("peer-b")
      let summaryA = try host.windowsCreate(
        peerKey: peerA,
        agentDisplayName: "Agent\u{202E}Evil\u{001B}[31mName",
        profileID: profileA.id,
        initialURL: "https://a.example.test/")
      let summaryB = try host.windowsCreate(
        peerKey: peerB,
        agentDisplayName: "Peer B",
        profileID: profileB.id,
        initialURL: "https://b.example.test/")

      let controllerA = try host.sessionController(peerKey: peerA, profileID: profileA.id)
      let tabA = try #require(controllerA.store.session.selectedSpace.selectedTabID)
      try await Self.waitForLiveTab(tabA, in: controllerA)

      // BiDi overrides and ANSI escapes are stripped from displayName, banner, and window title.
      #expect(!controllerA.agentDisplayName.contains("\u{202E}"))
      #expect(!controllerA.agentDisplayName.contains("\u{001B}"))
      #expect(!controllerA.window.title.contains("\u{202E}"))
      #expect(!controllerA.window.title.contains("\u{001B}"))
      #expect(controllerA.window.title.contains("\u{2068}"))

      // Peer B probing Peer A's windowID with a different profile MUST receive the exact same
      // generic sessionNotFound error as a non-existent windowID (zero cross-peer/profile oracle).
      var otherPeerError: AgentControlError?
      do {
        _ = try host.windowsFocus(
          peerKey: peerB, profileID: profileB.id, windowID: summaryA.windowID)
      } catch let error as AgentControlError {
        otherPeerError = error
      }
      var missingError: AgentControlError?
      do {
        _ = try host.windowsFocus(
          peerKey: peerB, profileID: profileB.id, windowID: "NON-EXISTENT-WINDOW")
      } catch let error as AgentControlError {
        missingError = error
      }
      #expect(otherPeerError == missingError)
      #expect(otherPeerError?.code == "session_not_found")

      // Extension popup targeting the agent window is immediately closed without opening panel.
      runtime.onExtensionPopup?(["id": "ext-pop-1", "windowID": controllerA.windowID])
      #expect(runtime.closedExtensionPopupWindowIDs.contains(controllerA.windowID))
      #expect(controllerA.engine.extensionPanel == nil)

      // Restricted navigation/redirect (chrome-extension://) in onTabChanged synchronously blocks
      // the tab BEFORE deferred discard runs so verifyTabOwnership immediately rejects it.
      #expect(AgentBrowserHost.recentInteractionGraceWindow >= .seconds(6))
      let pageA = try host.pageController(peerKey: peerA, profileID: profileA.id)
      runtime.onTabChanged?(
        tabA.uuidString, "chrome-extension://abcdefghijklmnopabcdefghijklmnop/popup.html",
        "Ext", false, false, false)
      #expect(controllerA.isTabBlocked(tabA))
      #expect(controllerA.blockedTabIDs.contains(tabA.uuidString))

      // A blocked tab ID must NEVER be re-adopted or re-added to agentOwnedTabIDs via onNewTab.
      let clientA = try #require(
        events.router.clients.first(where: { $0.windowID == controllerA.windowID }))
      clientA.onNewTab?(
        tabA.uuidString, profileA.id.uuidString, "https://a.example.test/reappear", nil, true)
      #expect(controllerA.isTabBlocked(tabA))
      #expect(!controllerA.isAgentOwnedTab(tabA))

      do {
        _ = try pageA.verifyTabOwnership(tabA)
        Issue.record("Expected verifyTabOwnership to immediately reject blocked tab before discard")
      } catch let error as AgentControlError {
        #expect(error.code == "url_blocked")
        #expect(error.exitCode == 5)
      }
      // Verify AgentDOMLoadState is wired for wait conditions without colliding with PR 1 symbols.
      let loadCondition = AgentWaitCondition.loadState(AgentDOMLoadState.complete)
      #expect(loadCondition == .loadState(.complete))
      try await Task.sleep(for: .milliseconds(15))
      #expect(runtime.discardedTabIDs.contains(tabA.uuidString))

      // NSWindow.willCloseNotification revokes session synchronously on main thread.
      NotificationCenter.default.post(
        name: NSWindow.willCloseNotification, object: controllerA.window)
      #expect(controllerA.isRevoked)
      #expect(controllerA.isClosed)
      #expect(controllerA.stopReason == .windowClosed)

      // stopSessions(forProfileID:) and stopSessions(forPeerKey:profileID:) terminate live sessions.
      let controllerB = try host.sessionController(peerKey: peerB, profileID: profileB.id)
      #expect(host.stopSessions(forPeerKey: peerB, profileID: profileB.id) == 1)
      #expect(controllerB.isRevoked)
      #expect(controllerB.stopReason == .approvalRevoked)

      _ = try host.windowsCreate(
        peerKey: peerA, agentDisplayName: "Agent A2", profileID: profileA.id)
      let controllerA2 = try host.sessionController(peerKey: peerA, profileID: profileA.id)
      #expect(host.stopSessions(forProfileID: profileA.id) == 1)
      #expect(controllerA2.isRevoked)
      #expect(controllerA2.stopReason == .profileDisabled)
      #expect(summaryB.windowID != summaryA.windowID)
    }
  }

  /// Plain `NSObject` implementing the ObjC selectors WITHOUT declaring any Swift protocol conformance.
  @MainActor
  private final class SelectorOnlyAutomationTarget: NSObject {
    var calledMethod: String?
    var calledTabID: String?

    @objc var automationSupported: Bool { true }

    @objc(automationCall:params:tabID:profileID:windowID:completion:)
    func automationCall(
      _ method: String, params: NSDictionary, tabID: String, profileID: String, windowID: String,
      completion: @escaping (NSDictionary?, NSError?) -> Void
    ) {
      calledMethod = method
      calledTabID = tabID
      completion(["ok": true, "method": method], nil)
    }
  }

  @MainActor
  private final class FocusTrackingTestWindow: NSWindow {
    var orderFrontCount = 0
    var makeKeyAndOrderFrontCount = 0

    override func orderFront(_ sender: Any?) {
      orderFrontCount += 1
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
      makeKeyAndOrderFrontCount += 1
    }
  }

  @MainActor
  private final class MockTrustedAutomationDriver: AgentAutomationDriver {
    let supportsTrustedAutomation = true
    var methodsCalled: [String] = []
    var lastUploadBackendNodeId: Int?
    var lastUploadHadRefKey = false
    var lastKeyEventModifiers: Int?
    var dispatchedKeys: [String] = []
    var lastKeyDownParams: [String: Any]?
    var lastKeyUpParams: [String: Any]?
    var insertTextCallCount = 0

    func automationCall(
      _ method: String, params: [String: Any], tabID: String, profileID: String, windowID: String
    ) async throws -> [String: Any] {
      methodsCalled.append(method)
      if method == "DOM.setFileInputFiles" {
        lastUploadBackendNodeId = params["backendNodeId"] as? Int
        lastUploadHadRefKey = params["ref"] != nil
      }
      if method == "Input.insertText" {
        insertTextCallCount += 1
      }
      if method == "Input.dispatchKeyEvent" {
        lastKeyEventModifiers = params["modifiers"] as? Int
        if let key = params["key"] as? String {
          dispatchedKeys.append(key)
        }
        if params["type"] as? String == "keyDown" {
          lastKeyDownParams = params
        } else if params["type"] as? String == "keyUp" {
          lastKeyUpParams = params
        }
      }
      return ["ok": true]
    }
  }

  @MainActor
  private final class AgentIsolationTestRuntime: ARCChromiumRuntime {
    nonisolated(unsafe) var windows: [String: FocusTrackingTestWindow] = [:]
    nonisolated(unsafe) var privateWindows: [String: NSWindow] = [:]
    nonisolated(unsafe) var privateContainers: [String: NSView] = [:]
    nonisolated(unsafe) var closedWindowIDs: [String] = []
    nonisolated(unsafe) var tabWindows: [String: String] = [:]
    nonisolated(unsafe) var tabProfiles: [String: String] = [:]
    nonisolated(unsafe) var exitedFullscreenTabs: [String] = []
    nonisolated(unsafe) var discardedTabIDs: [String] = []
    nonisolated(unsafe) var resolvedJavaScriptDialogIDs: [String] = []
    nonisolated(unsafe) var resolvedPrintIDs: [String] = []
    nonisolated(unsafe) var rejectedHTTPAuthIDs: [String] = []
    nonisolated(unsafe) var resolvedExternalAppIDs: [String] = []
    nonisolated(unsafe) var activeElementSensitive = false
    nonisolated(unsafe) var downloadsDir: URL = FileManager.default.temporaryDirectory
    nonisolated(unsafe) var inspectorMethodsCalled: [String] = []
    nonisolated(unsafe) var developerMethodsCalled: [String] = []
    nonisolated(unsafe) var closedExtensionPopupWindowIDs: [String] = []
    nonisolated(unsafe) var maskRemovalCount = 0
    nonisolated(unsafe) var delayCaptureScreenshot = false
    nonisolated(unsafe) var delayDescribeNode = false
    nonisolated(unsafe) var injectScriptException: String?
    nonisolated(unsafe) var failMaskApplyOnce = false
    nonisolated(unsafe) var dropMaskRemoveCallback = false
    nonisolated(unsafe) var dropReleaseObjectCallback = false
    nonisolated(unsafe) var probeFormMethodOverride: String?

    @MainActor
    func closeAllWindows() {
      for window in windows.values { window.close() }
      windows.removeAll()
      for window in privateWindows.values { window.close() }
      privateWindows.removeAll()
      privateContainers.removeAll()
    }

    override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
      completion(nil)
    }

    override func createWindowID(_ windowID: String) throws {
      windows[windowID] = MainActor.assumeIsolated {
        let window = FocusTrackingTestWindow(
          contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
      }
    }

    override func closeWindowID(_ windowID: String) -> Bool {
      closedWindowIDs.append(windowID)
      let removed = windows.removeValue(forKey: windowID)
      MainActor.assumeIsolated { removed?.close() }
      return true
    }

    override func createPrivateContextID(
      _ contextID: String, sourceProfileID: String,
      completion: @escaping @MainActor @Sendable (Bool, (any Error)?) -> Void
    ) {
      completion(true, nil)
    }

    override func createPrivateWindowID(
      _ windowID: String, contextID: String, tabID: String, url: String
    ) throws {
      let window = MainActor.assumeIsolated {
        let win = NSWindow(
          contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
          styleMask: [.titled, .closable], backing: .buffered, defer: true)
        win.isReleasedWhenClosed = false
        return win
      }
      let container = MainActor.assumeIsolated {
        NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
      }
      privateWindows[windowID] = window
      privateContainers[windowID] = container
    }

    override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
      privateWindows[windowID]
    }

    override func hostView(forPrivateWindowID windowID: String, contextID: String) -> NSView? {
      privateContainers[windowID]
    }

    override func closePrivateWindowID(
      _ windowID: String, contextID: String,
      completion: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
      let removed = privateWindows.removeValue(forKey: windowID)
      privateContainers.removeValue(forKey: windowID)
      MainActor.assumeIsolated { removed?.close() }
      completion(true)
    }

    override func releasePrivateContextID(_ contextID: String) -> Bool {
      true
    }

    override func isWindowOpenID(_ windowID: String) -> Bool {
      windows[windowID] != nil
    }

    override func window(forID windowID: String) -> NSWindow? {
      windows[windowID]
    }

    override func hostView(forWindowID windowID: String) -> NSView? {
      let win = windows[windowID]
      return MainActor.assumeIsolated { win?.contentView }
    }

    override func openTabID(
      _ tabID: String, profileID: String, windowID: String, url: String
    ) throws {
      tabWindows[tabID] = windowID
      tabProfiles[tabID] = profileID
    }

    override func navigateTabID(
      _ tabID: String, profileID: String, windowID: String, url: String
    ) -> Bool {
      tabWindows[tabID] == windowID
    }

    override func closeTabID(_ tabID: String) {
      let win = tabWindows.removeValue(forKey: tabID)
      tabProfiles.removeValue(forKey: tabID)
      if let win { onTabClosed?(tabID, win) }
    }

    override func discardTabID(_ tabID: String) {
      discardedTabIDs.append(tabID)
      let win = tabWindows.removeValue(forKey: tabID)
      tabProfiles.removeValue(forKey: tabID)
      if let win { onTabClosed?(tabID, win) }
    }

    override func windowID(forTabID tabID: String) -> String? {
      tabWindows[tabID]
    }

    override func profileID(forTabID tabID: String) -> String? {
      tabProfiles[tabID]
    }

    override func placeTabIDs(
      _ tabIDs: [String], pinnedIDs: [String], profileID: String, windowID: String
    ) -> Bool {
      true
    }

    override func exitFullscreen(
      forTabID tabID: String, windowID: String, profileID: String
    ) -> Bool {
      exitedFullscreenTabs.append(tabID)
      return true
    }

    override func resolveJavaScriptDialogRequestID(
      _ requestID: String, accepted: Bool, input: String?
    ) {
      resolvedJavaScriptDialogIDs.append(requestID)
    }

    override func resolvePrintRequestID(_ requestID: String, accepted: Bool) {
      resolvedPrintIDs.append(requestID)
    }

    override func resolveHTTPAuthRequestID(
      _ requestID: String, tabID: String, username: String?, password: String?
    ) {
      if username == nil && password == nil {
        rejectedHTTPAuthIDs.append(requestID)
      }
    }

    override func resolveExternalAppRequestID(_ requestID: String, accepted: Bool) {
      resolvedExternalAppIDs.append(requestID)
    }

    override func closeExtensionPopup(forWindowID windowID: String) {
      closedExtensionPopupWindowIDs.append(windowID)
    }

    override func extensions(forProfileID profileID: String) -> [[String: Any]] { [] }
    override func refreshDownloads(forProfileID profileID: String) {}
    override func bookmarks(
      forProfileID profileID: String,
      completion: @escaping @MainActor @Sendable ([AnyHashable: Any]?, (any Error)?) -> Void
    ) {
      completion([:], nil)
    }

    override func history(
      forProfileID profileID: String, limit: Int,
      completion: @escaping @MainActor @Sendable ([[AnyHashable: Any]]?, (any Error)?) -> Void
    ) {
      completion([], nil)
    }

    override func downloadsDirectory(forProfileID profileID: String) -> URL? {
      downloadsDir
    }

    override func beginInspector(
      forTabID tabID: String, profileID: String, windowID: String
    ) -> Bool { true }

    override func endInspector(forTabID tabID: String) {}

    override func inspectorCall(
      _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
      windowID: String,
      completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
    ) {
      inspectorMethodsCalled.append(method)
      if method == "DOM.describeNode" {
        if delayDescribeNode {
          DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) {
            MainActor.assumeIsolated {
              completion(["node": ["backendNodeId": 4242]], nil)
            }
          }
          return
        }
        completion(["node": ["backendNodeId": 4242]], nil)
        return
      }
      if method == "Runtime.releaseObject" {
        if dropReleaseObjectCallback {
          return
        }
        completion([:], nil)
        return
      }
      if method == "Runtime.evaluate", params["returnByValue"] as? Bool == false {
        completion(["result": ["objectId": "obj-1"]], nil)
        return
      }
      completion(["result": ["value": true]], nil)
    }

    override func beginDeveloperSession(
      forTabID tabID: String, profileID: String, windowID: String
    ) -> Bool { true }

    override func endDeveloperSession(forTabID tabID: String, profileID: String, windowID: String) {
    }

    override func developerCall(
      _ method: String, params: [AnyHashable: Any], tabID: String, profileID: String,
      windowID: String,
      completion: @escaping @MainActor @Sendable ([String: Any]?, (any Error)?) -> Void
    ) {
      developerMethodsCalled.append(method)
      if method == "Page.captureScreenshot" {
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10]).base64EncodedString()
        if delayCaptureScreenshot {
          DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) {
            MainActor.assumeIsolated {
              completion(["data": png], nil)
            }
          }
          return
        }
        completion(["data": png], nil)
        return
      }
      guard method == "Runtime.evaluate", let expression = params["expression"] as? String else {
        completion(["result": ["value": true]], nil)
        return
      }
      if let injectedException = injectScriptException {
        completion(
          ["exceptionDetails": ["exception": ["description": injectedException]]], nil)
        return
      }
      if expression.contains("removeAttribute(maskedAttr)") {
        maskRemovalCount += 1
        if dropMaskRemoveCallback {
          return
        }
        completion(["result": ["value": true]], nil)
        return
      }
      if params["returnByValue"] as? Bool == false {
        completion(["result": ["objectId": "obj-1"]], nil)
        return
      }
      if expression.contains("skippedCrossOriginFrames") {
        completion(
          [
            "result": [
              "value": [
                "url": "https://form.example.test/",
                "origin": "https://form.example.test",
                "title": "Demo Form",
                "documentSequence": 1,
                "snapshotGeneration": 1,
                "elements": [
                  [
                    "ref": "@e1", "role": "textbox", "tag": "input", "name": "Search",
                    "inputType": "text", "isSensitive": false,
                    "origin": "https://form.example.test",
                    "frameOrigin": "https://form.example.test",
                    "rect": ["x": 10.0, "y": 20.0, "width": 200.0, "height": 32.0],
                    "siblingIndex": 0, "domPath": "body[0]/form[0]/input[0]",
                  ],
                  [
                    "ref": "@e2", "role": "textbox", "tag": "input", "name": "Password",
                    "inputType": "password", "isSensitive": true,
                    "origin": "https://form.example.test",
                    "frameOrigin": "https://form.example.test",
                    "rect": ["x": 10.0, "y": 60.0, "width": 200.0, "height": 32.0],
                    "siblingIndex": 1, "domPath": "body[0]/form[0]/input[1]",
                  ],
                ],
                "visibleText": "Demo Form\n[REDACTED:sensitive]",
                "skippedCrossOriginFrames": 0,
                "skippedExtensionFrames": 0,
              ]
            ]
          ], nil)
      } else if expression.contains("data-shaar-agent-mask-host") {
        if failMaskApplyOnce {
          failMaskApplyOnce = false
          completion(
            ["exceptionDetails": ["exception": ["description": "Mask apply failed mid-overlay"]]],
            nil)
          return
        }
        completion(
          [
            "result": [
              "value": [
                "maskedCount": 1, "maskedCrossOriginFrames": 0, "hasCrossOriginFrames": false,
                "fullPageVerified": false, "scrollHeight": 1800, "viewportHeight": 640,
              ]
            ]
          ], nil)
      } else if expression.contains("crossOrigin: false") {
        completion(
          [
            "result": [
              "value": [
                "isSensitive": activeElementSensitive, "tag": "input", "crossOrigin": false,
              ]
            ]
          ], nil)
      } else if expression.contains("occludingTag: fields.occludingTag") {
        let isSecond = expression.contains("\"@e2\"")
        var probeValue: [String: Any] = [
          "stale": false,
          "connected": true,
          "origin": "https://form.example.test",
          "frameOrigin": "https://form.example.test",
          "role": "textbox",
          "tag": "input",
          "name": isSecond ? "Password" : "Search",
          "inputType": isSecond ? "password" : "text",
          "isSensitive": isSecond,
          "rect": ["x": 10.0, "y": isSecond ? 60.0 : 20.0, "width": 200.0, "height": 32.0],
          "siblingIndex": isSecond ? 1 : 0,
          "domPath": isSecond ? "body[0]/form[0]/input[1]" : "body[0]/form[0]/input[0]",
          "occluded": false,
        ]
        if let overrideMethod = probeFormMethodOverride {
          probeValue["formMethod"] = overrideMethod
        }
        completion(["result": ["value": probeValue]], nil)
      } else {
        completion(["result": ["value": ["ok": true]]], nil)
      }
    }
  }
#endif
