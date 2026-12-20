// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import ChromiumBridge
  import Foundation

  /// Summary of a single tab inside a bound agent window.
  struct AgentTabSummary: Codable, Equatable, Sendable {
    let tabID: UUID
    let windowID: String
    let profileID: UUID
    let url: String
    let title: String
    let isActive: Bool
    let isLoading: Bool
    let isAgentOwned: Bool
  }

  /// Structured snapshot output returned to CLI/MCP callers with untrusted-content wrapping.
  struct AgentSnapshotResult: Codable, Equatable, Sendable {
    let tabID: UUID
    let windowID: String
    let profileID: UUID
    let url: String
    let origin: String
    let title: String
    let documentSequence: UInt64
    let snapshotGeneration: UInt64
    let refs: [AgentSnapshotRef]
    let untrustedContent: AgentWindowUntrustedContent.Envelope
    let skippedCrossOriginFrames: Int
    let skippedExtensionFrames: Int
  }

  /// Validated PNG screenshot result with sensitive-field masking metadata.
  struct AgentScreenshotResult: Equatable, Sendable {
    let tabID: UUID
    let windowID: String
    let profileID: UUID
    let pngData: Data
    let maskedSensitiveFields: Int
    let maskedCrossOriginFrames: Int
    let captureBeyondViewport: Bool
  }

  /// DOM `document.readyState` load states supported by `wait`.
  /// Named `AgentDOMLoadState` to avoid symbol collisions with `ShaarAgentProtocol.AgentLoadState`.
  enum AgentDOMLoadState: String, Codable, Sendable {
    case loading
    case interactive
    case complete
  }

  /// Wait predicates supported by `wait`.
  enum AgentWaitCondition: Equatable, Sendable {
    case selector(String)
    case text(String)
    case urlContains(String)
    case urlEquals(String)
    case loadState(AgentDOMLoadState)
  }

  /// Result returned when a `wait` predicate matches.
  struct AgentWaitResult: Codable, Equatable, Sendable {
    let matched: Bool
    let tabID: UUID
    let url: String
    let readyState: String
    let elapsedMs: Int
  }

  /// Profile-scoped download summary exposed to an agent session.
  struct AgentDownloadSummary: Codable, Equatable, Sendable {
    let id: String
    let profileID: UUID
    let filename: String
    let source: String
    let state: String
    let paused: Bool
    let dangerous: Bool
    let receivedBytes: Int64
    let totalBytes: Int64?
  }

  /// Validated download detail returned by `download get`.
  struct AgentDownloadDetail: Codable, Equatable, Sendable {
    let summary: AgentDownloadSummary
    let path: String?
    let copiedTo: String?
  }

  /// Input dispatch mode reported on every interaction reply.
  enum AgentInputMode: String, Codable, Equatable, Sendable {
    case trustedEngine = "trusted_engine"
    case domFallback = "dom_fallback"
  }

  /// Result of a verified interaction (`click`, `fill`, `press`, `scroll`, `upload`).
  struct AgentInteractionResult: Codable, Equatable, Sendable {
    let action: AgentInteractionKind
    let tabID: UUID
    let ref: String?
    let inputMode: AgentInputMode
    let trustedEngineInputAvailable: Bool
    let documentSequence: UInt64
    let snapshotGeneration: UInt64
  }

  /// Implements all Phase 1 (ABI < 28) and ABI >= 28 trusted-engine page operations on a
  /// single bound `(AgentSessionWindowController, boundProfileID)` session with weak session
  /// lifetime safety, in-flight cancellation, and triple-tuple ownership verification.
  @MainActor
  final class AgentPageController {
    private static let pngMagic: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
    private static let maxScreenshotBase64Bytes = 44 * 1024 * 1024
    static let maxFillValueUTF8Bytes = 65_536
    private static let defaultTeardownTimeout: Duration = .seconds(2)
    private static let forbiddenCommandKeyTokens: Set<String> = [
      "cmd", "command", "meta", "metaleft", "metaright",
      "os", "osleft", "osright", "super", "win",
      "controlormeta", "cmdorctrl", "⌘",
      "commandorcontrol", "commandorctrl", "cmdorcontrol", "controlorcommand", "ctrlorcmd",
      "metaorcontrol", "metaorctrl",
      "superleft", "superright", "winleft", "winright",
      "cmdleft", "cmdright", "commandleft", "commandright",
      "leftmeta", "rightmeta", "windows",
      "lmeta", "rmeta", "lcmd", "rcmd",
      "metakey", "commandkey",
    ]

    weak var session: AgentSessionWindowController?
    let boundProfileID: UUID
    private let isProfileDeleting: (UUID) -> Bool
    private let automationDriver: any AgentAutomationDriver
    private let onInteractionStateChanged: ((Bool) -> Void)?
    private var tabOperationQueues: [UUID: TabOperationQueue] = [:]
    private(set) var refRegistry = AgentRefRegistry()
    /// Bounded wait for teardown cleanup callbacks (`removeScreenshotMask`, `releaseInspectorObject`).
    var teardownCallbackTimeout: Duration = defaultTeardownTimeout

    init(
      session: AgentSessionWindowController,
      isProfileDeleting: @escaping (UUID) -> Bool,
      automationDriver: (any AgentAutomationDriver)? = nil,
      onInteractionStateChanged: ((Bool) -> Void)? = nil
    ) {
      self.session = session
      self.boundProfileID = session.boundProfileID
      self.isProfileDeleting = isProfileDeleting
      self.automationDriver =
        automationDriver ?? RuntimeAgentAutomationDriver(runtime: session.engine.runtime)
      self.onInteractionStateChanged = onInteractionStateChanged
      session.onDocumentNavigated = { [weak self] tabID in
        self?.recordNavigation(tabID: tabID)
      }
    }

    var supportsTrustedAutomation: Bool {
      automationDriver.supportsTrustedAutomation
    }

    func recordNavigation(tabID: UUID) {
      _ = refRegistry.recordNavigation(tabID: tabID)
    }

    // MARK: - Session Lifetime & Triple-Tuple Ownership Verification

    private func requireSession() throws -> AgentSessionWindowController {
      guard let session else {
        throw AgentControlError.windowUnavailable("The agent session window has been released.")
      }
      return session
    }

    @discardableResult
    func verifySessionReady() throws -> AgentSessionWindowController {
      let session = try requireSession()
      guard !session.store.isPrivate else {
        throw AgentControlError.privateWindowForbidden
      }
      guard !isProfileDeleting(boundProfileID) else {
        throw AgentControlError.profileDeleting(boundProfileID)
      }
      guard !session.isRevoked, !session.isClosed, !session.engine.isClosed else {
        throw AgentControlError.windowUnavailable("The agent session window is closed or revoked.")
      }
      guard session.engine.runtime.isWindowOpenID(session.windowID) else {
        throw AgentControlError.windowUnavailable(
          "Native window \(session.windowID) is no longer open.")
      }
      return session
    }

    /// Runs an async page operation bound to the session's cancellation table so `stop()`
    /// and external task cancellation immediately cancel the task and every step re-verifies liveness.
    private func runCancellableOperation<T: Sendable>(
      tracksInteraction: Bool = false,
      _ body: @escaping @MainActor (AgentSessionWindowController) async throws -> T
    ) async throws -> T {
      let activeSession = try verifySessionReady()
      if tracksInteraction {
        onInteractionStateChanged?(true)
      }
      defer {
        if tracksInteraction {
          onInteractionStateChanged?(false)
        }
      }
      let task = Task<T, any Error> { @MainActor in
        try Task.checkCancellation()
        let current = try self.verifySessionReady()
        return try await body(current)
      }
      let opToken = activeSession.registerActiveOperation {
        task.cancel()
      }
      defer {
        activeSession.unregisterActiveOperation(opToken)
      }
      do {
        let value = try await withTaskCancellationHandler {
          try await task.value
        } onCancel: {
          task.cancel()
        }
        _ = try verifySessionReady()
        return value
      } catch is CancellationError {
        throw AgentControlError.windowUnavailable("Operation cancelled because session stopped.")
      }
    }

    /// Serializes multi-step page operations per tab so concurrent screenshots cannot interfere
    /// with each other's masks and concurrent clicks/presses cannot steal focus mid-sequence.
    private func withSerializedTabOperation<T: Sendable>(
      tabID: UUID,
      _ body: @MainActor () async throws -> T
    ) async throws -> T {
      let queue: TabOperationQueue
      if let existing = tabOperationQueues[tabID] {
        queue = existing
      } else {
        let created = TabOperationQueue()
        tabOperationQueues[tabID] = created
        queue = created
      }
      try await queue.acquire()
      defer {
        queue.release()
        if !queue.isActive && tabOperationQueues[tabID] === queue {
          tabOperationQueues.removeValue(forKey: tabID)
        }
      }
      try Task.checkCancellation()
      _ = try verifySessionReady()
      return try await body()
    }

    /// Verifies `(windowID, profileID, tabID, !isPrivate, !deleting, liveTabs, runtime.profileID)`.
    @discardableResult
    func verifyTabOwnership(_ tabID: UUID) throws -> BrowserTab {
      let session = try verifySessionReady()
      guard !session.isTabBlocked(tabID) else {
        throw AgentControlError.urlBlocked(
          "Tab \(tabID.uuidString) navigated to a restricted URL and has been blocked.")
      }
      let runtime = session.engine.runtime
      let tabKey = tabID.uuidString
      let canonicalBoundProfile = boundProfileID.uuidString.uppercased()

      if let runtimeProfileRaw = runtime.profileID(forTabID: tabKey) {
        let canonicalRuntimeProfile =
          UUID(uuidString: runtimeProfileRaw)?.uuidString.uppercased()
          ?? runtimeProfileRaw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard canonicalRuntimeProfile == canonicalBoundProfile else {
          throw AgentControlError.crossProfileAccessDenied(
            requestedProfileID: UUID(uuidString: runtimeProfileRaw),
            boundProfileID: boundProfileID)
        }
      }

      guard let tab = session.store.session.selectedSpace.tabs.first(where: { $0.id == tabID }),
        session.store.session.profileID(forTabID: tabID) == boundProfileID
      else {
        throw AgentControlError.tabNotFound(tabID)
      }

      guard session.engine.liveTabs.contains(tabID),
        runtime.windowID(forTabID: tabKey) == session.windowID
      else {
        throw AgentControlError.tabNotFound(tabID)
      }

      guard let runtimeProfileRaw = runtime.profileID(forTabID: tabKey) else {
        throw AgentControlError.crossProfileAccessDenied(
          requestedProfileID: nil, boundProfileID: boundProfileID)
      }
      let canonicalRuntimeProfile =
        UUID(uuidString: runtimeProfileRaw)?.uuidString.uppercased()
        ?? runtimeProfileRaw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
      guard canonicalRuntimeProfile == canonicalBoundProfile else {
        throw AgentControlError.crossProfileAccessDenied(
          requestedProfileID: UUID(uuidString: runtimeProfileRaw),
          boundProfileID: boundProfileID)
      }

      return tab
    }

    private func resolveTargetTabID(_ requested: UUID?) throws -> UUID {
      let session = try verifySessionReady()
      if let requested {
        _ = try verifyTabOwnership(requested)
        return requested
      }
      guard let selected = session.store.session.selectedSpace.selectedTabID else {
        throw AgentControlError.tabNotFound(UUID())
      }
      _ = try verifyTabOwnership(selected)
      return selected
    }

    // MARK: - Tabs, Open, Close

    func tabs() throws -> [AgentTabSummary] {
      let session = try verifySessionReady()
      let selectedID = session.store.session.selectedSpace.selectedTabID
      let runtime = session.engine.runtime
      let canonicalBoundProfile = boundProfileID.uuidString.uppercased()
      return session.store.session.selectedSpace.tabs.compactMap { tab in
        guard !session.isTabBlocked(tab.id),
          session.store.session.profileID(forTabID: tab.id) == boundProfileID
        else {
          return nil
        }
        if let runtimeProfile = runtime.profileID(forTabID: tab.id.uuidString) {
          let canonical =
            UUID(uuidString: runtimeProfile)?.uuidString.uppercased()
            ?? runtimeProfile.uppercased()
          guard canonical == canonicalBoundProfile else { return nil }
        }
        return AgentTabSummary(
          tabID: tab.id,
          windowID: session.windowID,
          profileID: boundProfileID,
          url: tab.url.absoluteString,
          title: tab.title,
          isActive: tab.id == selectedID,
          isLoading: session.engine.pages[tab.id]?.loading ?? false,
          isAgentOwned: session.isAgentOwnedTab(tab.id))
      }
    }

    @discardableResult
    func open(urlString: String, tabID: UUID? = nil, newTab: Bool = false) throws -> AgentTabSummary
    {
      let session = try verifySessionReady()
      let validURL = try AgentWindowURLPolicy.validateOpenURL(urlString)
      onInteractionStateChanged?(true)
      defer { onInteractionStateChanged?(false) }
      session.enforceNoHTMLFullscreen()

      if let explicitTabID = tabID {
        _ = try verifyTabOwnership(explicitTabID)
        return try navigateExistingTab(explicitTabID, to: validURL, in: session)
      }

      if !newTab, let currentID = session.store.session.selectedSpace.selectedTabID,
        session.engine.liveTabs.contains(currentID)
      {
        _ = try verifyTabOwnership(currentID)
        return try navigateExistingTab(currentID, to: validURL, in: session)
      }

      let previousIDs = Set(session.store.session.selectedSpace.tabs.map(\.id))
      session.store.perform(.open(validURL))
      guard
        let created = session.store.session.selectedSpace.tabs.first(where: {
          !previousIDs.contains($0.id)
        })
      else {
        throw AgentControlError.runtimeFailure("Failed to open a new tab in the agent window.")
      }
      session.registerAgentOwnedTab(created.id)
      session.engine.reconcile()
      _ = refRegistry.recordNavigation(tabID: created.id)
      return AgentTabSummary(
        tabID: created.id,
        windowID: session.windowID,
        profileID: boundProfileID,
        url: created.url.absoluteString,
        title: created.title,
        isActive: session.store.session.selectedSpace.selectedTabID == created.id,
        isLoading: session.engine.pages[created.id]?.loading ?? true,
        isAgentOwned: true)
    }

    private func navigateExistingTab(
      _ tabID: UUID, to url: URL, in session: AgentSessionWindowController
    ) throws -> AgentTabSummary {
      let navigated = session.engine.runtime.navigateTabID(
        tabID.uuidString,
        profileID: boundProfileID.uuidString,
        windowID: session.windowID,
        url: url.absoluteString)
      guard navigated else {
        throw AgentControlError.runtimeFailure(
          "Engine refused navigation for tab \(tabID.uuidString).")
      }
      _ = refRegistry.recordNavigation(tabID: tabID)
      let currentTitle =
        session.store.session.selectedSpace.tabs.first(where: { $0.id == tabID })?.title
        ?? BrowserTab.fallbackTitle(for: url)
      return AgentTabSummary(
        tabID: tabID,
        windowID: session.windowID,
        profileID: boundProfileID,
        url: url.absoluteString,
        title: currentTitle,
        isActive: session.store.session.selectedSpace.selectedTabID == tabID,
        isLoading: true,
        isAgentOwned: session.isAgentOwnedTab(tabID))
    }

    func close(tabID: UUID, force: Bool = false, confirmed: Bool = false) throws {
      let session = try verifySessionReady()
      _ = try verifyTabOwnership(tabID)
      if !session.isAgentOwnedTab(tabID) {
        guard force && confirmed else {
          throw AgentControlError.tabNotOwnedByAgent(tabID)
        }
      }
      session.store.closeTab(tabID)
      session.forgetAgentOwnedTab(tabID)
      refRegistry.removeTab(tabID)
    }

    // MARK: - Snapshot & Screenshot

    func snapshot(
      tabID: UUID? = nil, maxNodes: Int = 400, includeCrossOriginFrames: Bool = false
    ) async throws -> AgentSnapshotResult {
      try await runCancellableOperation { session in
        let targetTabID = try self.resolveTargetTabID(tabID)
        return try await self.withSerializedTabOperation(tabID: targetTabID) {
          let tab = try self.verifyTabOwnership(targetTabID)
          _ = try AgentWindowURLPolicy.validateOpenURL(tab.url)
          session.enforceNoHTMLFullscreen()

          let nextIDs = self.refRegistry.nextSnapshotIdentifiers(for: targetTabID)
          let script = AgentSnapshotScript.snapshotScript(
            sessionToken: session.sessionToken,
            documentSequence: nextIDs.documentSequence,
            snapshotGeneration: nextIDs.snapshotGeneration,
            maxNodes: maxNodes,
            includeCrossOriginFrames: includeCrossOriginFrames)

          let rawValue = try await self.evaluateScript(script, tabID: targetTabID)
          guard let payload = rawValue as? [String: Any] else {
            throw AgentControlError.runtimeFailure(
              "Snapshot evaluation returned an invalid payload.")
          }

          // Re-verify session & tab ownership after async hop, and fail closed on invalid URLs (M2).
          _ = try self.verifyTabOwnership(targetTabID)
          guard let pageURL = payload["url"] as? String,
            let parsed = URL(string: pageURL)
          else {
            throw AgentControlError.urlBlocked("Snapshot returned an invalid or missing page URL.")
          }
          _ = try AgentWindowURLPolicy.validateOpenURL(parsed)
          let pageOrigin =
            payload["origin"] as? String ?? AgentWindowURLPolicy.originString(for: parsed)
          let pageTitle = AgentSnapshotScript.sanitizeAccessibleLabel(
            payload["title"] as? String ?? tab.title, maxLength: 256)
          let rawElements = payload["elements"] as? [[String: Any]] ?? []
          let fingerprints: [AgentElementFingerprint] = rawElements.map { row in
            let rectDict = row["rect"] as? [String: Any] ?? [:]
            let rect = AgentElementRect(
              x: Self.doubleValue(rectDict["x"]),
              y: Self.doubleValue(rectDict["y"]),
              width: Self.doubleValue(rectDict["width"]),
              height: Self.doubleValue(rectDict["height"]))
            return AgentElementFingerprint(
              role: row["role"] as? String ?? "",
              tag: row["tag"] as? String ?? "",
              name: row["name"] as? String ?? "",
              inputType: row["inputType"] as? String,
              autocomplete: row["autocomplete"] as? String,
              href: row["href"] as? String,
              formAction: row["formAction"] as? String,
              formMethod: row["formMethod"] as? String,
              formRole: row["formRole"] as? String,
              buttonType: row["buttonType"] as? String,
              hasFileInputInForm: row["hasFileInputInForm"] as? Bool ?? false,
              hasCredentialFieldInForm: row["hasCredentialFieldInForm"] as? Bool ?? false,
              hasMultilineComposer: row["hasMultilineComposer"] as? Bool ?? false,
              isInAlertDialog: row["isInAlertDialog"] as? Bool ?? false,
              isDestructiveStyled: row["isDestructiveStyled"] as? Bool ?? false,
              hasNonSearchInputsInForm: row["hasNonSearchInputsInForm"] as? Bool ?? false,
              isSameOriginSearchForm: row["isSameOriginSearchForm"] as? Bool ?? false,
              isSensitive: row["isSensitive"] as? Bool ?? false,
              origin: row["origin"] as? String ?? pageOrigin,
              frameOrigin: row["frameOrigin"] as? String ?? pageOrigin,
              rect: rect,
              siblingIndex: Self.intValue(row["siblingIndex"]),
              domPath: row["domPath"] as? String ?? "")
          }

          let recorded = try self.refRegistry.recordSnapshot(
            tabID: targetTabID,
            items: fingerprints,
            documentSequence: nextIDs.documentSequence,
            snapshotGeneration: nextIDs.snapshotGeneration)

          let visibleText = payload["visibleText"] as? String ?? ""
          let elementLines = recorded.refs.map { item -> String in
            let valueNote =
              item.fingerprint.isSensitive
              ? " \(AgentSnapshotScript.redactedSensitiveMarker)" : ""
            return
              "\(item.ref) [\(item.fingerprint.role)] \(item.fingerprint.name)\(valueNote)"
          }
          let combinedContent =
            ([pageTitle] + elementLines + ["---", visibleText])
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
          let wrapped = AgentWindowUntrustedContent.wrap(combinedContent, origin: pageOrigin)

          return AgentSnapshotResult(
            tabID: targetTabID,
            windowID: session.windowID,
            profileID: self.boundProfileID,
            url: pageURL,
            origin: pageOrigin,
            title: pageTitle,
            documentSequence: recorded.documentSequence,
            snapshotGeneration: recorded.snapshotGeneration,
            refs: recorded.refs,
            untrustedContent: wrapped,
            skippedCrossOriginFrames: Self.intValue(payload["skippedCrossOriginFrames"]),
            skippedExtensionFrames: Self.intValue(payload["skippedExtensionFrames"]))
        }
      }
    }

    func screenshot(
      tabID: UUID? = nil, captureBeyondViewport: Bool = false
    ) async throws -> AgentScreenshotResult {
      try await runCancellableOperation { session in
        let targetTabID = try self.resolveTargetTabID(tabID)
        return try await self.withSerializedTabOperation(tabID: targetTabID) {
          let tab = try self.verifyTabOwnership(targetTabID)
          _ = try AgentWindowURLPolicy.validateOpenURL(tab.url)
          session.enforceNoHTMLFullscreen()

          let maskID = UUID().uuidString
          do {
            let maskResult = try await self.evaluateScript(
              AgentSnapshotScript.screenshotMaskApplyScript(
                sessionToken: session.sessionToken, maskID: maskID),
              tabID: targetTabID)
            guard let maskDict = maskResult as? [String: Any] else {
              throw AgentControlError.screenshotMaskUnverified(
                "Could not verify sensitive-field masking before screenshot capture.")
            }

            let maskedCount = Self.intValue(maskDict["maskedCount"])
            let maskedCrossOriginFrames = Self.intValue(maskDict["maskedCrossOriginFrames"])
            let fullPageVerified = maskDict["fullPageVerified"] as? Bool ?? false
            let hasCrossOriginFrames = maskDict["hasCrossOriginFrames"] as? Bool ?? true
            let hasUnverifiedTopLayerCrossOriginFrame =
              maskDict["hasUnverifiedTopLayerCrossOriginFrame"] as? Bool ?? false

            // Refuse captureBeyondViewport whenever masking is not verified across the full page.
            if captureBeyondViewport, !fullPageVerified || hasCrossOriginFrames {
              throw AgentControlError.screenshotMaskUnverified(
                "Refusing captureBeyondViewport because sensitive-field masking cannot be verified across the full page."
              )
            }
            // On viewport screenshots, refuse if any top-layer or viewport cross-origin iframe
            // could not be covered by an opaque top-layer overlay.
            if hasUnverifiedTopLayerCrossOriginFrame
              || (hasCrossOriginFrames && maskedCrossOriginFrames <= 0)
            {
              throw AgentControlError.screenshotMaskUnverified(
                "Refusing screenshot because unmasked cross-origin iframes are present.")
            }
            _ = try self.verifyTabOwnership(targetTabID)
            let reply = try await self.developerCall(
              "Page.captureScreenshot",
              params: ["format": "png", "captureBeyondViewport": captureBeyondViewport],
              tabID: targetTabID)
            guard let encoded = reply["data"] as? String,
              encoded.utf8.count <= Self.maxScreenshotBase64Bytes,
              let pngData = Data(base64Encoded: encoded),
              pngData.starts(with: Self.pngMagic)
            else {
              throw AgentControlError.runtimeFailure(
                "Screenshot capture did not return valid PNG data.")
            }
            _ = try self.verifyTabOwnership(targetTabID)
            await self.removeScreenshotMask(maskID: maskID, tabID: targetTabID)
            return AgentScreenshotResult(
              tabID: targetTabID,
              windowID: session.windowID,
              profileID: self.boundProfileID,
              pngData: pngData,
              maskedSensitiveFields: maskedCount,
              maskedCrossOriginFrames: maskedCrossOriginFrames,
              captureBeyondViewport: captureBeyondViewport)
          } catch {
            await self.removeScreenshotMask(maskID: maskID, tabID: targetTabID)
            throw error
          }
        }
      }
    }

    /// Runs screenshot mask removal without checking `Task.isCancelled` so task cancellation
    /// never leaves permanent opaque overlays on the live page.
    private func removeScreenshotMask(maskID: String, tabID: UUID) async {
      guard let session, !session.isTabBlocked(tabID) else { return }
      let profileIDString = boundProfileID.uuidString
      let tabIDString = tabID.uuidString
      let script = AgentSnapshotScript.screenshotMaskRemoveScript(maskID: maskID)
      let runtime = session.engine.runtime
      let windowID = session.windowID
      guard runtime.isWindowOpenID(windowID),
        runtime.windowID(forTabID: tabIDString) == windowID
      else {
        return
      }
      let startedSession = runtime.beginDeveloperSession(
        forTabID: tabIDString, profileID: profileIDString, windowID: windowID)
      defer {
        if startedSession {
          runtime.endDeveloperSession(
            forTabID: tabIDString, profileID: profileIDString, windowID: windowID)
        }
      }
      await awaitBoundedCleanup { done in
        runtime.developerCall(
          "Runtime.evaluate",
          params: ["expression": script, "returnByValue": true, "awaitPromise": false],
          tabID: tabIDString, profileID: profileIDString, windowID: windowID
        ) { _, _ in
          done()
        }
      }
    }

    /// Waits for a teardown cleanup callback without propagating parent task cancellation,
    /// bounded by `teardownCallbackTimeout` so a dropped Chromium callback cannot deadlock
    /// `TabOperationQueue` permanently.
    private func awaitBoundedCleanup(
      _ start: @MainActor (@escaping @Sendable () -> Void) -> Void
    ) async {
      let gate = CancellableContinuation<Void, Never>()
      let timeout = teardownCallbackTimeout
      var timer: Task<Void, Never>?
      defer { timer?.cancel() }
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        gate.install(continuation)
        timer = Task.detached(priority: .utility) {
          do {
            try await Task.sleep(for: timeout)
            gate.resume(returning: ())
          } catch {
            // Cancelled because cleanup completed before timeout.
          }
        }
        start {
          gate.resume(returning: ())
        }
      }
    }

    // MARK: - Wait & Downloads

    func wait(
      tabID: UUID? = nil, condition: AgentWaitCondition, timeoutMs: Int = 10_000,
      pollIntervalMs: Int = 100
    ) async throws -> AgentWaitResult {
      try await runCancellableOperation { session in
        let targetTabID = try self.resolveTargetTabID(tabID)
        let clampedTimeout = max(50, min(timeoutMs, 120_000))
        let clampedInterval = max(10, min(pollIntervalMs, 1_000))
        let started = ContinuousClock.now
        let deadline = started + .milliseconds(clampedTimeout)

        while true {
          try Task.checkCancellation()
          let tab = try self.verifyTabOwnership(targetTabID)
          let elapsed = Int(
            started.duration(to: .now).components.seconds * 1_000
              + started.duration(to: .now).components.attoseconds / 1_000_000_000_000_000)

          switch condition {
          case .urlContains(let needle):
            if tab.url.absoluteString.contains(needle) {
              return AgentWaitResult(
                matched: true, tabID: targetTabID, url: tab.url.absoluteString,
                readyState: session.engine.pages[targetTabID]?.loading == true
                  ? "loading" : "complete",
                elapsedMs: max(0, elapsed))
            }
          case .urlEquals(let exact):
            if tab.url.absoluteString == exact {
              return AgentWaitResult(
                matched: true, tabID: targetTabID, url: tab.url.absoluteString,
                readyState: session.engine.pages[targetTabID]?.loading == true
                  ? "loading" : "complete",
                elapsedMs: max(0, elapsed))
            }
          case .selector(let selector):
            if let dict = try await self.evaluateScript(
              AgentSnapshotScript.waitConditionScript(
                sessionToken: session.sessionToken, selector: selector),
              tabID: targetTabID) as? [String: Any],
              dict["matched"] as? Bool == true
            {
              _ = try self.verifyTabOwnership(targetTabID)
              return AgentWaitResult(
                matched: true, tabID: targetTabID,
                url: dict["url"] as? String ?? tab.url.absoluteString,
                readyState: dict["readyState"] as? String ?? "interactive",
                elapsedMs: max(0, elapsed))
            }
          case .text(let needle):
            if let dict = try await self.evaluateScript(
              AgentSnapshotScript.waitConditionScript(
                sessionToken: session.sessionToken, text: needle),
              tabID: targetTabID) as? [String: Any],
              dict["matched"] as? Bool == true
            {
              _ = try self.verifyTabOwnership(targetTabID)
              return AgentWaitResult(
                matched: true, tabID: targetTabID,
                url: dict["url"] as? String ?? tab.url.absoluteString,
                readyState: dict["readyState"] as? String ?? "interactive",
                elapsedMs: max(0, elapsed))
            }
          case .loadState(let desired):
            if let dict = try await self.evaluateScript(
              AgentSnapshotScript.waitConditionScript(
                sessionToken: session.sessionToken, loadState: desired.rawValue),
              tabID: targetTabID) as? [String: Any],
              dict["matched"] as? Bool == true
            {
              _ = try self.verifyTabOwnership(targetTabID)
              return AgentWaitResult(
                matched: true, tabID: targetTabID,
                url: dict["url"] as? String ?? tab.url.absoluteString,
                readyState: dict["readyState"] as? String ?? desired.rawValue,
                elapsedMs: max(0, elapsed))
            }
          }

          if ContinuousClock.now >= deadline {
            throw AgentControlError.timeout(
              "Timed out after \(clampedTimeout)ms waiting for condition.")
          }
          try await Task.sleep(for: .milliseconds(clampedInterval))
        }
      }
    }

    func downloadsList() throws -> [AgentDownloadSummary] {
      let session = try verifySessionReady()
      return session.engine.downloads.items(in: boundProfileID).map { item in
        AgentDownloadSummary(
          id: item.id,
          profileID: item.profileID,
          filename: item.filename,
          source: item.source,
          state: item.state.rawValue,
          paused: item.paused,
          dangerous: item.dangerous,
          receivedBytes: item.receivedBytes,
          totalBytes: item.totalBytes)
      }
    }

    func downloadGet(id: String, copyTo destinationURL: URL? = nil) throws -> AgentDownloadDetail {
      let session = try verifySessionReady()
      guard
        let item = session.engine.downloads.items(in: boundProfileID).first(where: { $0.id == id })
      else {
        throw AgentControlError.invalidArgument("Download '\(id)' was not found in this profile.")
      }
      guard !item.dangerous else {
        throw AgentControlError.dangerousDownloadRefused(
          "Download '\(id)' is flagged as dangerous and cannot be copied or retrieved.")
      }
      let summary = AgentDownloadSummary(
        id: item.id,
        profileID: item.profileID,
        filename: item.filename,
        source: item.source,
        state: item.state.rawValue,
        paused: item.paused,
        dangerous: item.dangerous,
        receivedBytes: item.receivedBytes,
        totalBytes: item.totalBytes)

      // M3: Validate item.fileURL via BrowserEngine.validatedDownloadURL in BOTH branches.
      let validatedSource: URL?
      if let candidate = item.fileURL,
        let directory = session.engine.runtime.downloadsDirectory(
          forProfileID: boundProfileID.uuidString)
      {
        validatedSource = BrowserEngine.validatedDownloadURL(candidate, in: directory)
      } else {
        validatedSource = nil
      }

      guard let destinationURL else {
        return AgentDownloadDetail(summary: summary, path: validatedSource?.path, copiedTo: nil)
      }
      guard item.state == .finished, let source = validatedSource else {
        throw AgentControlError.invalidArgument(
          "Download '\(id)' is not finished or its file is outside the profile downloads folder.")
      }
      let validatedDestination = try AgentFilePathPolicy.validateDownloadDestination(destinationURL)
      do {
        try FileManager.default.copyItem(at: source, to: validatedDestination)
      } catch {
        throw AgentControlError.runtimeFailure(
          "Could not copy download '\(id)': \(error.localizedDescription)")
      }
      return AgentDownloadDetail(
        summary: summary, path: source.path, copiedTo: validatedDestination.path)
    }

    // MARK: - Verified Interactions (Trusted ABI >= 28 + Phase 1 guarded dom_fallback)

    func click(
      tabID: UUID? = nil, ref: String, allowDomFallback: Bool = true,
      expectedDocumentSequence: UInt64? = nil, expectedSnapshotGeneration: UInt64? = nil
    ) async throws -> AgentInteractionResult {
      try await runCancellableOperation(tracksInteraction: true) { session in
        try self.ensureNoConsentSheet(in: session)
        let targetTabID = try self.resolveTargetTabID(tabID)
        return try await self.withSerializedTabOperation(tabID: targetTabID) {
          try self.ensureNoConsentSheet(in: session)
          let (resolved, probe) = try await self.resolveAndValidateRef(
            tabID: targetTabID, ref: ref, action: .click,
            expectedDocumentSequence: expectedDocumentSequence,
            expectedSnapshotGeneration: expectedSnapshotGeneration)

          if self.automationDriver.supportsTrustedAutomation {
            let cx = probe.rect.centerX
            let cy = probe.rect.centerY
            try await self.trustedStep(
              "Input.dispatchMouseEvent",
              params: ["type": "mouseMoved", "x": cx, "y": cy],
              tabID: targetTabID)
            try await self.trustedStep(
              "Input.dispatchMouseEvent",
              params: [
                "type": "mousePressed", "x": cx, "y": cy, "button": "left", "clickCount": 1,
              ],
              tabID: targetTabID)
            try await self.trustedStep(
              "Input.dispatchMouseEvent",
              params: [
                "type": "mouseReleased", "x": cx, "y": cy, "button": "left", "clickCount": 1,
              ],
              tabID: targetTabID)
            return AgentInteractionResult(
              action: .click, tabID: targetTabID, ref: resolved.ref, inputMode: .trustedEngine,
              trustedEngineInputAvailable: true,
              documentSequence: resolved.documentSequence,
              snapshotGeneration: resolved.snapshotGeneration)
          }

          guard allowDomFallback else {
            throw AgentControlError.unsupportedEngineCapability(
              "Trusted click requires an engine with ABI >= 1.\(AgentWindowAutomationABI.minimumABIMinor)."
            )
          }

          let script = AgentSnapshotScript.domFallbackClickScript(
            sessionToken: session.sessionToken, ref: resolved)
          try await self.runDomFallback(script, ref: resolved.ref, tabID: targetTabID)
          return AgentInteractionResult(
            action: .click, tabID: targetTabID, ref: resolved.ref, inputMode: .domFallback,
            trustedEngineInputAvailable: false,
            documentSequence: resolved.documentSequence,
            snapshotGeneration: resolved.snapshotGeneration)
        }
      }
    }

    func fill(
      tabID: UUID? = nil, ref: String, value: String, submit: Bool = false,
      allowDomFallback: Bool = true,
      expectedDocumentSequence: UInt64? = nil, expectedSnapshotGeneration: UInt64? = nil
    ) async throws -> AgentInteractionResult {
      try await runCancellableOperation(tracksInteraction: true) { session in
        try self.ensureNoConsentSheet(in: session)
        guard value.utf8.count <= Self.maxFillValueUTF8Bytes else {
          throw AgentControlError.invalidArgument(
            "Fill value exceeds maximum length of \(Self.maxFillValueUTF8Bytes) UTF-8 bytes.")
        }
        let targetTabID = try self.resolveTargetTabID(tabID)
        return try await self.withSerializedTabOperation(tabID: targetTabID) {
          try self.ensureNoConsentSheet(in: session)
          let (resolved, probe) = try await self.resolveAndValidateRef(
            tabID: targetTabID, ref: ref, action: .fill,
            expectedDocumentSequence: expectedDocumentSequence,
            expectedSnapshotGeneration: expectedSnapshotGeneration)

          if resolved.fingerprint.isSensitive || probe.isSensitive {
            throw AgentControlError.sensitiveFieldRefused(
              "Refusing to fill sensitive field '\(resolved.ref)'.")
          }

          if self.automationDriver.supportsTrustedAutomation {
            let cx = probe.rect.centerX
            let cy = probe.rect.centerY
            try await self.trustedStep(
              "Input.dispatchMouseEvent",
              params: [
                "type": "mousePressed", "x": cx, "y": cy, "button": "left", "clickCount": 1,
              ],
              tabID: targetTabID)
            try await self.trustedStep(
              "Input.dispatchMouseEvent",
              params: [
                "type": "mouseReleased", "x": cx, "y": cy, "button": "left", "clickCount": 1,
              ],
              tabID: targetTabID)
            // Re-verify focused element sensitivity after click before modifying text.
            try await self.ensureActiveElementNotSensitive(tabID: targetTabID, session: session)
            if value.isEmpty {
              // Engine ABI 1.28 rejects empty `Input.insertText`; clear via verified DOM script.
              let clearScript = AgentSnapshotScript.domFallbackFillScript(
                sessionToken: session.sessionToken, ref: resolved, value: "", submit: false)
              try await self.runDomFallback(clearScript, ref: resolved.ref, tabID: targetTabID)
            } else {
              try await self.trustedStep(
                "Input.insertText",
                params: ["text": value],
                tabID: targetTabID)
            }
            if submit {
              try await self.trustedStep(
                "Input.dispatchKeyEvent",
                params: [
                  "type": "keyDown", "key": "Enter", "windowsVirtualKeyCode": 13, "text": "\r",
                ],
                tabID: targetTabID)
              try await self.trustedStep(
                "Input.dispatchKeyEvent",
                params: ["type": "keyUp", "key": "Enter", "windowsVirtualKeyCode": 13],
                tabID: targetTabID)
            }
            return AgentInteractionResult(
              action: .fill, tabID: targetTabID, ref: resolved.ref, inputMode: .trustedEngine,
              trustedEngineInputAvailable: true,
              documentSequence: resolved.documentSequence,
              snapshotGeneration: resolved.snapshotGeneration)
          }

          guard allowDomFallback else {
            throw AgentControlError.unsupportedEngineCapability(
              "Trusted text input requires an engine with ABI >= 1.\(AgentWindowAutomationABI.minimumABIMinor)."
            )
          }

          let script = AgentSnapshotScript.domFallbackFillScript(
            sessionToken: session.sessionToken, ref: resolved, value: value, submit: submit)
          try await self.runDomFallback(script, ref: resolved.ref, tabID: targetTabID)
          return AgentInteractionResult(
            action: .fill, tabID: targetTabID, ref: resolved.ref, inputMode: .domFallback,
            trustedEngineInputAvailable: false,
            documentSequence: resolved.documentSequence,
            snapshotGeneration: resolved.snapshotGeneration)
        }
      }
    }

    func press(
      tabID: UUID? = nil, key: String, modifiers: [String] = [], ref: String? = nil,
      allowDomFallback: Bool = true,
      expectedDocumentSequence: UInt64? = nil, expectedSnapshotGeneration: UInt64? = nil
    ) async throws -> AgentInteractionResult {
      try await runCancellableOperation(tracksInteraction: true) { session in
        try self.ensureNoConsentSheet(in: session)
        let parsedPress = try Self.validatePressKeyAndModifiers(
          key: key, modifiers: modifiers)
        let normalizedKey = parsedPress.key

        let targetTabID = try self.resolveTargetTabID(tabID)
        return try await self.withSerializedTabOperation(tabID: targetTabID) {
          try self.ensureNoConsentSheet(in: session)
          var resolved: AgentSnapshotRef?
          if let ref {
            resolved = try await self.resolveAndValidateRef(
              tabID: targetTabID, ref: ref, action: .press,
              expectedDocumentSequence: expectedDocumentSequence,
              expectedSnapshotGeneration: expectedSnapshotGeneration
            ).0
          }

          // C4: Check activeElement sensitivity before ANY press (even untargeted press).
          try await self.ensureActiveElementNotSensitive(tabID: targetTabID, session: session)

          let docSeq =
            resolved?.documentSequence ?? self.refRegistry.documentSequence(for: targetTabID)
          let snapGen =
            resolved?.snapshotGeneration ?? self.refRegistry.snapshotGeneration(for: targetTabID)

          if self.automationDriver.supportsTrustedAutomation {
            // C4: For ref-targeted press in trusted mode, explicitly focus verified ref first.
            if let resolved {
              let focusScript = AgentSnapshotScript.focusVerifiedRefScript(
                sessionToken: session.sessionToken, ref: resolved)
              try await self.runDomFallback(focusScript, ref: resolved.ref, tabID: targetTabID)
              try await self.ensureActiveElementNotSensitive(tabID: targetTabID, session: session)
            }
            var keyDownParams: [String: Any] = ["type": "keyDown", "key": normalizedKey]
            var keyUpParams: [String: Any] = ["type": "keyUp", "key": normalizedKey]
            if normalizedKey == "Enter" {
              keyDownParams["windowsVirtualKeyCode"] = 13
              keyDownParams["text"] = "\r"
              keyUpParams["windowsVirtualKeyCode"] = 13
            }
            if parsedPress.cdpBitmask != 0 {
              keyDownParams["modifiers"] = parsedPress.cdpBitmask
              keyUpParams["modifiers"] = parsedPress.cdpBitmask
            }
            try await self.trustedStep(
              "Input.dispatchKeyEvent",
              params: keyDownParams,
              tabID: targetTabID)
            try await self.trustedStep(
              "Input.dispatchKeyEvent",
              params: keyUpParams,
              tabID: targetTabID)
            return AgentInteractionResult(
              action: .press, tabID: targetTabID, ref: resolved?.ref, inputMode: .trustedEngine,
              trustedEngineInputAvailable: true,
              documentSequence: docSeq, snapshotGeneration: snapGen)
          }

          guard allowDomFallback else {
            throw AgentControlError.unsupportedEngineCapability(
              "Trusted key dispatch requires an engine with ABI >= 1.\(AgentWindowAutomationABI.minimumABIMinor)."
            )
          }

          let script = AgentSnapshotScript.domFallbackPressScript(
            sessionToken: session.sessionToken, ref: resolved, key: normalizedKey,
            modifiers: parsedPress.normalizedNames)
          try await self.runDomFallback(
            script, ref: resolved?.ref ?? "document", tabID: targetTabID)
          return AgentInteractionResult(
            action: .press, tabID: targetTabID, ref: resolved?.ref, inputMode: .domFallback,
            trustedEngineInputAvailable: false,
            documentSequence: docSeq, snapshotGeneration: snapGen)
        }
      }
    }

    func scroll(
      tabID: UUID? = nil, deltaX: Double = 0, deltaY: Double, ref: String? = nil,
      allowDomFallback: Bool = true,
      expectedDocumentSequence: UInt64? = nil, expectedSnapshotGeneration: UInt64? = nil
    ) async throws -> AgentInteractionResult {
      try await runCancellableOperation(tracksInteraction: true) { session in
        try self.ensureNoConsentSheet(in: session)
        guard deltaX.isFinite && deltaY.isFinite else {
          throw AgentControlError.invalidArgument("Scroll deltas must be finite numbers.")
        }
        let targetTabID = try self.resolveTargetTabID(tabID)
        return try await self.withSerializedTabOperation(tabID: targetTabID) {
          try self.ensureNoConsentSheet(in: session)
          var resolved: AgentSnapshotRef?
          var probe: AgentRefLiveProbe?
          if let ref {
            let pair = try await self.resolveAndValidateRef(
              tabID: targetTabID, ref: ref, action: .scroll,
              expectedDocumentSequence: expectedDocumentSequence,
              expectedSnapshotGeneration: expectedSnapshotGeneration)
            resolved = pair.0
            probe = pair.1
          }

          let docSeq =
            resolved?.documentSequence ?? self.refRegistry.documentSequence(for: targetTabID)
          let snapGen =
            resolved?.snapshotGeneration ?? self.refRegistry.snapshotGeneration(for: targetTabID)

          if self.automationDriver.supportsTrustedAutomation {
            let x = probe?.rect.centerX ?? 100
            let y = probe?.rect.centerY ?? 100
            try await self.trustedStep(
              "Input.dispatchMouseEvent",
              params: [
                "type": "mouseWheel", "x": x, "y": y, "deltaX": deltaX, "deltaY": deltaY,
              ],
              tabID: targetTabID)
            return AgentInteractionResult(
              action: .scroll, tabID: targetTabID, ref: resolved?.ref, inputMode: .trustedEngine,
              trustedEngineInputAvailable: true,
              documentSequence: docSeq, snapshotGeneration: snapGen)
          }

          guard allowDomFallback else {
            throw AgentControlError.unsupportedEngineCapability(
              "Trusted scroll input requires an engine with ABI >= 1.\(AgentWindowAutomationABI.minimumABIMinor)."
            )
          }

          let script = AgentSnapshotScript.domFallbackScrollScript(
            sessionToken: session.sessionToken, ref: resolved, deltaX: deltaX, deltaY: deltaY)
          try await self.runDomFallback(script, ref: resolved?.ref ?? "window", tabID: targetTabID)
          return AgentInteractionResult(
            action: .scroll, tabID: targetTabID, ref: resolved?.ref, inputMode: .domFallback,
            trustedEngineInputAvailable: false,
            documentSequence: docSeq, snapshotGeneration: snapGen)
        }
      }
    }

    func upload(
      tabID: UUID? = nil, ref: String, filePaths: [String],
      expectedDocumentSequence: UInt64? = nil, expectedSnapshotGeneration: UInt64? = nil
    ) async throws -> AgentInteractionResult {
      try await runCancellableOperation(tracksInteraction: true) { session in
        try self.ensureNoConsentSheet(in: session)
        // H7: Validate upload paths (canonical regular files, no symlinks, no sensitive dirs).
        let validatedPaths = try AgentFilePathPolicy.validateUploadPaths(filePaths)
        // Strictly unsupported on engines older than ABI 1.28; never use DOM fallback for uploads.
        guard self.automationDriver.supportsTrustedAutomation else {
          throw AgentControlError.unsupportedEngineCapability(
            "File upload requires an engine with ABI >= 1.\(AgentWindowAutomationABI.minimumABIMinor)."
          )
        }
        let targetTabID = try self.resolveTargetTabID(tabID)
        return try await self.withSerializedTabOperation(tabID: targetTabID) {
          try self.ensureNoConsentSheet(in: session)
          let (resolved, _) = try await self.resolveAndValidateRef(
            tabID: targetTabID, ref: ref, action: .upload,
            expectedDocumentSequence: expectedDocumentSequence,
            expectedSnapshotGeneration: expectedSnapshotGeneration)

          // H7: Resolve backendNodeId matching patch 0190 (`DOM.setFileInputFiles`).
          let backendNodeId = try await self.resolveBackendNodeID(
            for: resolved, tabID: targetTabID, session: session)

          try await self.trustedStep(
            "DOM.setFileInputFiles",
            params: ["files": validatedPaths, "backendNodeId": backendNodeId],
            tabID: targetTabID)
          return AgentInteractionResult(
            action: .upload, tabID: targetTabID, ref: resolved.ref, inputMode: .trustedEngine,
            trustedEngineInputAvailable: true,
            documentSequence: resolved.documentSequence,
            snapshotGeneration: resolved.snapshotGeneration)
        }
      }
    }

    // MARK: - Private Helpers

    private func ensureNoConsentSheet(in session: AgentSessionWindowController) throws {
      guard !session.isConsentSheetActive else {
        throw AgentControlError.consentSheetActive
      }
    }

    /// Re-verifies session liveness, consent-sheet state, and tab ownership right before
    /// every individual trusted engine step (C3 + H3).
    private func trustedStep(
      _ method: String, params: [String: Any], tabID: UUID
    ) async throws {
      try Task.checkCancellation()
      let session = try verifySessionReady()
      try ensureNoConsentSheet(in: session)
      _ = try verifyTabOwnership(tabID)
      _ = try await automationDriver.automationCall(
        method, params: params, tabID: tabID.uuidString, profileID: boundProfileID.uuidString,
        windowID: session.windowID)
      _ = try verifyTabOwnership(tabID)
    }

    private func ensureActiveElementNotSensitive(
      tabID: UUID, session: AgentSessionWindowController
    ) async throws {
      let script = AgentSnapshotScript.probeActiveElementScript(sessionToken: session.sessionToken)
      let raw = try await evaluateScript(script, tabID: tabID)
      guard let dict = raw as? [String: Any] else {
        throw AgentControlError.sensitiveFieldRefused(
          "Could not verify that the focused element is non-sensitive.")
      }
      if dict["isSensitive"] as? Bool == true || dict["crossOrigin"] as? Bool == true {
        throw AgentControlError.sensitiveFieldRefused(
          "Refusing key press while a sensitive or cross-origin field has focus.")
      }
    }

    /// Resolves `backendNodeId` through the engine's Inspector capability (`beginInspector` /
    /// `inspectorCall`) because `DOM.describeNode` has `inspector = true, developer = false`.
    private func resolveBackendNodeID(
      for ref: AgentSnapshotRef, tabID: UUID, session: AgentSessionWindowController
    ) async throws -> Int {
      _ = try verifyTabOwnership(tabID)
      let runtime = session.engine.runtime
      let windowID = session.windowID
      let profileIDString = boundProfileID.uuidString
      let tabIDString = tabID.uuidString
      let startedInspector = runtime.beginInspector(
        forTabID: tabIDString, profileID: profileIDString, windowID: windowID)
      defer {
        if startedInspector {
          runtime.endInspector(forTabID: tabIDString)
        }
      }

      let script = AgentSnapshotScript.resolveElementHandleScript(
        sessionToken: session.sessionToken, ref: ref.ref,
        expectedDocumentSequence: ref.documentSequence,
        expectedSnapshotGeneration: ref.snapshotGeneration)
      let evalResult = try await rawInspectorCall(
        "Runtime.evaluate",
        params: ["expression": script, "returnByValue": false, "awaitPromise": false],
        tabID: tabID)
      guard let remoteObj = evalResult["result"] as? [String: Any],
        let objectId = remoteObj["objectId"] as? String, !objectId.isEmpty
      else {
        throw AgentControlError.staleRef(
          "Could not resolve live DOM node handle for '\(ref.ref)'.")
      }

      var released = false
      do {
        let describe = try await rawInspectorCall(
          "DOM.describeNode", params: ["objectId": objectId], tabID: tabID)
        released = true
        await releaseInspectorObject(objectId: objectId, tabID: tabID, session: session)
        guard let node = describe["node"] as? [String: Any],
          let backendNodeId = Self.optionalIntValue(node["backendNodeId"]),
          backendNodeId > 0
        else {
          throw AgentControlError.staleRef(
            "Could not resolve backendNodeId for '\(ref.ref)'.")
        }
        return backendNodeId
      } catch {
        if !released {
          await releaseInspectorObject(objectId: objectId, tabID: tabID, session: session)
        }
        throw error
      }
    }

    /// Releases a V8 `objectId` without checking `Task.isCancelled` so cancelled uploads never leak
    /// remote object handles in Chromium's Inspector session.
    private func releaseInspectorObject(
      objectId: String, tabID: UUID, session: AgentSessionWindowController
    ) async {
      guard !session.isTabBlocked(tabID) else { return }
      let profileIDString = boundProfileID.uuidString
      let tabIDString = tabID.uuidString
      let runtime = session.engine.runtime
      let windowID = session.windowID
      guard runtime.isWindowOpenID(windowID),
        runtime.windowID(forTabID: tabIDString) == windowID
      else {
        return
      }
      await awaitBoundedCleanup { done in
        runtime.inspectorCall(
          "Runtime.releaseObject",
          params: ["objectId": objectId],
          tabID: tabIDString, profileID: profileIDString, windowID: windowID
        ) { _, _ in
          done()
        }
      }
    }

    private static func containsForbiddenCommandScalar(_ value: String) -> Bool {
      value.unicodeScalars.contains { scalar in
        scalar.value == 0x2318 || scalar.value == 0xE03D || scalar.value == 0xE053
      }
    }

    private static func isKeyChordSeparator(_ ch: Character) -> Bool {
      ch == "+" || ch == "-" || ch == "_" || ch == "," || ch.isWhitespace
    }

    private static func splitKeyTokens(_ value: String) -> [String] {
      value.split(whereSeparator: isKeyChordSeparator).map(String.init)
    }

    private static func normalizePressToken(_ raw: String, allowSingleSpace: Bool) -> String {
      if allowSingleSpace && raw == " " {
        return " "
      }
      let nfkc = raw.precomposedStringWithCompatibilityMapping
      let filteredScalars = nfkc.unicodeScalars.filter {
        !AgentSnapshotScript.isStrippedInvisibleScalar($0, stripHebrewMarks: false)
      }
      let stripped = String(String.UnicodeScalarView(filteredScalars))
      return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Validates `press` key names and modifier lists, normalizing NFKC + stripping zero-width and
    /// invisible scalars, allowing literal single spacebar `" "`, rejecting ALL command/meta/OS/
    /// super/win aliases (including WebDriver PUA Meta scalars `\u{E03D}`/`\u{E053}`), rejecting
    /// chords in `key` (split on `+`, `-`, `_`, `,`, whitespace), and mapping allowed non-command
    /// modifiers passed via `--modifiers` to CDP bitmask values (`Alt=1`, `Ctrl=2`, `Shift=8`).
    private static func validatePressKeyAndModifiers(
      key rawKey: String, modifiers: [String]
    ) throws -> (key: String, cdpBitmask: Int, normalizedNames: [String]) {
      if containsForbiddenCommandScalar(rawKey) {
        throw AgentControlError.invalidArgument(
          "Command/Meta modifier key events are not supported; click the target button instead.")
      }
      let normalizedKey = normalizePressToken(rawKey, allowSingleSpace: true)
      guard !normalizedKey.isEmpty, normalizedKey.count <= 32 else {
        throw AgentControlError.invalidArgument("Key must be a non-empty key name.")
      }
      let loweredKey = normalizedKey.lowercased()
      let keyTokens = splitKeyTokens(loweredKey)
      if containsForbiddenCommandScalar(normalizedKey)
        || forbiddenCommandKeyTokens.contains(loweredKey)
        || keyTokens.contains(where: { forbiddenCommandKeyTokens.contains($0) })
      {
        throw AgentControlError.invalidArgument(
          "Command/Meta modifier key events are not supported; click the target button instead.")
      }
      if normalizedKey.count > 1, normalizedKey.contains(where: isKeyChordSeparator) {
        throw AgentControlError.invalidArgument(
          "Key chords are not supported in 'key'; pass a single key name and use '--modifiers' for allowed non-command modifiers."
        )
      }

      var cdpBitmask = 0
      var normalizedNames: [String] = []
      for rawMod in modifiers {
        if containsForbiddenCommandScalar(rawMod) {
          throw AgentControlError.invalidArgument(
            "Command/Meta modifier key events are not supported; click the target button instead.")
        }
        let normalizedMod = normalizePressToken(rawMod, allowSingleSpace: false)
        guard !normalizedMod.isEmpty else {
          throw AgentControlError.invalidArgument("Unsupported key modifier.")
        }
        let lowered = normalizedMod.lowercased()
        let modTokens = splitKeyTokens(lowered)
        if containsForbiddenCommandScalar(normalizedMod)
          || forbiddenCommandKeyTokens.contains(lowered)
          || modTokens.contains(where: { forbiddenCommandKeyTokens.contains($0) })
        {
          throw AgentControlError.invalidArgument(
            "Command/Meta modifier key events are not supported; click the target button instead.")
        }
        switch lowered {
        case "alt", "option", "opt", "altleft", "altright":
          cdpBitmask |= 1
          normalizedNames.append("alt")
        case "ctrl", "control", "controlleft", "controlright":
          cdpBitmask |= 2
          normalizedNames.append("control")
        case "shift", "shiftleft", "shiftright":
          cdpBitmask |= 8
          normalizedNames.append("shift")
        default:
          throw AgentControlError.invalidArgument("Unsupported key modifier.")
        }
      }
      return (normalizedKey, cdpBitmask, normalizedNames)
    }

    private func rawInspectorCall(
      _ method: String, params: [String: Any], tabID: UUID
    ) async throws -> [String: Any] {
      let session = try verifySessionReady()
      _ = try verifyTabOwnership(tabID)
      let runtime = session.engine.runtime
      let windowID = session.windowID
      let profileIDString = boundProfileID.uuidString
      let tabIDString = tabID.uuidString

      let gate = CancellableContinuation<Data, any Error>()
      let encoded = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          gate.install(continuation)
          guard !Task.isCancelled else {
            gate.resume(throwing: CancellationError())
            return
          }
          runtime.inspectorCall(
            method, params: params, tabID: tabIDString, profileID: profileIDString,
            windowID: windowID
          ) { result, error in
            if let error {
              gate.resume(throwing: error)
            } else if let result, JSONSerialization.isValidJSONObject(result),
              let data = try? JSONSerialization.data(withJSONObject: result)
            {
              gate.resume(returning: data)
            } else {
              gate.resume(
                throwing: AgentControlError.runtimeFailure(
                  "Inspector protocol call '\(method)' returned no valid JSON result."))
            }
          }
        }
      } onCancel: {
        gate.resume(throwing: CancellationError())
      }
      _ = try verifyTabOwnership(tabID)
      guard
        let decoded = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any]
      else {
        throw AgentControlError.runtimeFailure(
          "Inspector protocol call '\(method)' returned an unreadable reply.")
      }
      return decoded
    }

    private func resolveAndValidateRef(
      tabID: UUID, ref: String, action: AgentInteractionKind,
      expectedDocumentSequence: UInt64?, expectedSnapshotGeneration: UInt64?
    ) async throws -> (AgentSnapshotRef, AgentRefLiveProbe) {
      let session = try verifySessionReady()
      let resolved = try refRegistry.resolve(
        ref: ref, tabID: tabID,
        expectedDocumentSequence: expectedDocumentSequence,
        expectedSnapshotGeneration: expectedSnapshotGeneration)
      if action.refusesSensitiveTarget, resolved.fingerprint.isSensitive {
        throw AgentControlError.sensitiveFieldRefused(
          "Refusing \(action.rawValue) on sensitive field '\(resolved.ref)'.")
      }
      let script = AgentSnapshotScript.probeRefScript(
        sessionToken: session.sessionToken,
        ref: resolved.ref,
        expectedDocumentSequence: resolved.documentSequence,
        expectedSnapshotGeneration: resolved.snapshotGeneration)
      let raw = try await evaluateScript(script, tabID: tabID)
      guard let dict = raw as? [String: Any] else {
        throw AgentControlError.staleRef("Could not probe element '\(resolved.ref)'.")
      }
      if dict["stale"] as? Bool == true {
        throw AgentControlError.staleRef(
          "Reference '\(resolved.ref)' is stale after a page reload or newer snapshot.")
      }
      let rectDict = dict["rect"] as? [String: Any] ?? [:]
      let probe = AgentRefLiveProbe(
        connected: dict["connected"] as? Bool ?? false,
        origin: dict["origin"] as? String ?? "",
        frameOrigin: dict["frameOrigin"] as? String,
        role: dict["role"] as? String ?? "",
        tag: dict["tag"] as? String ?? "",
        name: dict["name"] as? String ?? "",
        inputType: dict["inputType"] as? String,
        autocomplete: dict["autocomplete"] as? String,
        href: dict["href"] as? String,
        formAction: dict["formAction"] as? String,
        formMethod: dict["formMethod"] as? String,
        formRole: dict["formRole"] as? String,
        buttonType: dict["buttonType"] as? String,
        hasFileInputInForm: dict["hasFileInputInForm"] as? Bool ?? false,
        hasCredentialFieldInForm: dict["hasCredentialFieldInForm"] as? Bool ?? false,
        hasMultilineComposer: dict["hasMultilineComposer"] as? Bool ?? false,
        isInAlertDialog: dict["isInAlertDialog"] as? Bool ?? false,
        isDestructiveStyled: dict["isDestructiveStyled"] as? Bool ?? false,
        hasNonSearchInputsInForm: dict["hasNonSearchInputsInForm"] as? Bool ?? false,
        isSameOriginSearchForm: dict["isSameOriginSearchForm"] as? Bool ?? false,
        isSensitive: dict["isSensitive"] as? Bool ?? false,
        rect: AgentElementRect(
          x: Self.doubleValue(rectDict["x"]),
          y: Self.doubleValue(rectDict["y"]),
          width: Self.doubleValue(rectDict["width"]),
          height: Self.doubleValue(rectDict["height"])),
        siblingIndex: Self.intValue(dict["siblingIndex"]),
        domPath: dict["domPath"] as? String ?? "",
        occluded: dict["occluded"] as? Bool ?? false,
        occludingTag: dict["occludingTag"] as? String)
      let refreshedSession = try verifySessionReady()
      try ensureNoConsentSheet(in: refreshedSession)
      try refRegistry.validateBeforeAction(ref: resolved, live: probe, action: action)
      return (resolved, probe)
    }

    private func runDomFallback(_ script: String, ref: String, tabID: UUID) async throws {
      let session = try verifySessionReady()
      try ensureNoConsentSheet(in: session)
      let raw = try await evaluateScript(script, tabID: tabID)
      guard let dict = raw as? [String: Any] else {
        throw AgentControlError.runtimeFailure("Fallback interaction returned an invalid reply.")
      }
      if dict["ok"] as? Bool == true { return }
      switch dict["error"] as? String {
      case "sensitive_field":
        throw AgentControlError.sensitiveFieldRefused(
          "Refusing interaction on sensitive field '\(ref)'.")
      case "occluded":
        throw AgentControlError.elementOccluded("Reference '\(ref)' is occluded.")
      case "mutated":
        throw AgentControlError.elementMutated(
          "Reference '\(ref)' mutated right before interaction dispatch.")
      case "stale_ref":
        throw AgentControlError.staleRef("Reference '\(ref)' is stale.")
      case "not_editable":
        throw AgentControlError.runtimeFailure(
          "Fallback interaction failed on '\(ref)': not_editable.")
      default:
        throw AgentControlError.runtimeFailure("Fallback interaction failed on '\(ref)'.")
      }
    }

    private func evaluateScript(_ expression: String, tabID: UUID) async throws -> Any? {
      let result = try await developerCall(
        "Runtime.evaluate",
        params: [
          "expression": expression,
          "returnByValue": true,
          "awaitPromise": false,
        ],
        tabID: tabID)
      if result["exceptionDetails"] is [String: Any] {
        // Never reflect raw untrusted page JS exception text into trusted error strings.
        throw AgentControlError.runtimeFailure(
          "Page script evaluation failed due to a JavaScript exception.")
      }
      return (result["result"] as? [String: Any])?["value"]
    }

    private func developerCall(
      _ method: String, params: [String: Any], tabID: UUID
    ) async throws -> [String: Any] {
      let session = try verifySessionReady()
      _ = try verifyTabOwnership(tabID)
      let runtime = session.engine.runtime
      let windowID = session.windowID
      let profileIDString = boundProfileID.uuidString
      let tabIDString = tabID.uuidString
      let startedSession = runtime.beginDeveloperSession(
        forTabID: tabIDString, profileID: profileIDString, windowID: windowID)
      defer {
        if startedSession {
          runtime.endDeveloperSession(
            forTabID: tabIDString, profileID: profileIDString, windowID: windowID)
        }
      }

      let gate = CancellableContinuation<Data, any Error>()
      let encoded = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          gate.install(continuation)
          guard !Task.isCancelled else {
            gate.resume(throwing: CancellationError())
            return
          }
          runtime.developerCall(
            method, params: params, tabID: tabIDString, profileID: profileIDString,
            windowID: windowID
          ) { result, error in
            if let error {
              gate.resume(throwing: error)
            } else if let result, JSONSerialization.isValidJSONObject(result),
              let data = try? JSONSerialization.data(withJSONObject: result)
            {
              gate.resume(returning: data)
            } else {
              gate.resume(
                throwing: AgentControlError.runtimeFailure(
                  "Developer protocol call '\(method)' returned no valid JSON result."))
            }
          }
        }
      } onCancel: {
        gate.resume(throwing: CancellationError())
      }
      _ = try verifyTabOwnership(tabID)
      guard
        let decoded = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any]
      else {
        throw AgentControlError.runtimeFailure(
          "Developer protocol call '\(method)' returned an unreadable reply.")
      }
      return decoded
    }

    private static func doubleValue(_ raw: Any?) -> Double {
      if let value = raw as? Double, value.isFinite { return value }
      if let value = raw as? NSNumber {
        let d = value.doubleValue
        return d.isFinite ? d : 0
      }
      return 0
    }

    private static func intValue(_ raw: Any?) -> Int {
      optionalIntValue(raw) ?? 0
    }

    private static func optionalIntValue(_ raw: Any?) -> Int? {
      if let value = raw as? Int { return value }
      if let value = raw as? NSNumber { return value.intValue }
      return nil
    }
  }

  /// FIFO `@MainActor` serialization gate for multi-step operations targeting the same tab.
  @MainActor
  private final class TabOperationQueue {
    private var isBusy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    var isActive: Bool {
      isBusy || !waiters.isEmpty
    }

    func acquire() async throws {
      try Task.checkCancellation()
      if !isBusy {
        isBusy = true
        return
      }
      let waiterID = UUID()
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation {
          (continuation: CheckedContinuation<Void, Error>) in
          if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
            return
          }
          if !isBusy {
            isBusy = true
            continuation.resume()
            return
          }
          waiters.append((id: waiterID, continuation: continuation))
        }
      } onCancel: {
        Task { @MainActor [weak self] in
          self?.cancelWaiter(id: waiterID)
        }
      }
    }

    func release() {
      if !waiters.isEmpty {
        let next = waiters.removeFirst()
        next.continuation.resume()
        return
      }
      isBusy = false
    }

    private func cancelWaiter(id: UUID) {
      if let index = waiters.firstIndex(where: { $0.id == id }) {
        let removed = waiters.remove(at: index)
        removed.continuation.resume(throwing: CancellationError())
      }
    }
  }
#endif
