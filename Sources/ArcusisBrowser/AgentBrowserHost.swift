// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import ChromiumBridge
  import Foundation

  /// Summary of an active ephemeral agent window.
  struct AgentWindowSummary: Codable, Equatable, Sendable {
    let sessionID: UUID
    let windowID: String
    let peerKey: String
    let agentDisplayName: String
    let profileID: UUID
    let profileName: String
    let permissionLevel: AgentWindowPermissionLevel
    let tabCount: Int
    let isPrivate: Bool
  }

  /// Minimal privacy-preserving status snapshot returned by `AgentBrowserHost.status()`.
  /// Never exposes profiles, normal/private window counts, or cross-peer active sessions.
  struct AgentHostStatus: Codable, Equatable, Sendable {
    let available: Bool
    let protocolVersion: Int
    let supportsTrustedAutomation: Bool
    let minimumTrustedAutomationABIMinor: UInt32
  }

  /// Coordinates ephemeral single-profile agent windows, deletion barriers, popup containment,
  /// and profile-isolated RPC routing without mutating `workspace.windows` or persisting state.
  @MainActor
  final class AgentBrowserHost {
    static let protocolVersion = 1

    let events: BrowserRuntimeEvents
    let workspace: BrowserWorkspaceStore
    private let presentsWindows: Bool
    private let automationDriver: any AgentAutomationDriver
    private(set) var deletingProfileIDs: Set<UUID> = []
    private var sessions: [AgentSessionBindingKey: AgentSessionWindowController] = [:]
    private var controllersByWindowID: [String: AgentSessionWindowController] = [:]
    private var pageControllers: [UUID: AgentPageController] = [:]
    private var activeInteractionCounts: [UUID: Int] = [:]
    private var recentInteractionDeadlines: [UUID: ContinuousClock.Instant] = [:]
    /// Exceeds Blink's 5-second `UserActivationV2` expiry window so delayed agent-triggered
    /// `window.open(..., "popup,noopener")` requests cannot escape into persistent user windows.
    static let recentInteractionGraceWindow: Duration = .seconds(6)
    private(set) var isDetached = false

    init(
      events: BrowserRuntimeEvents,
      workspace: BrowserWorkspaceStore,
      presentsWindows: Bool = true,
      automationDriver: (any AgentAutomationDriver)? = nil
    ) {
      self.events = events
      self.workspace = workspace
      self.presentsWindows = presentsWindows
      self.automationDriver =
        automationDriver ?? RuntimeAgentAutomationDriver(runtime: events.runtime)
    }

    /// Canonicalizes any UUID string (lowercase, mixed-case, or whitespace-padded) to `UUID`.
    static func canonicalUUID(_ raw: String) -> UUID? {
      UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Canonical uppercase UUID string for exact comparisons against runtime profile/tab IDs.
    static func canonicalUUIDString(_ raw: String) -> String? {
      canonicalUUID(raw)?.uuidString.uppercased()
    }

    var activeSessionCount: Int { sessions.count }

    func ownsWindow(_ windowID: String) -> Bool {
      controllersByWindowID[windowID] != nil
    }

    /// Resolves a profile from `workspace.catalog.profiles`, supporting spaceless profiles.
    func resolveProfile(_ profileID: UUID) throws -> BrowserProfile {
      guard !deletingProfileIDs.contains(profileID) else {
        throw AgentControlError.profileDeleting(profileID)
      }
      guard
        let profile = workspace.workspace.catalog.profiles.first(where: { $0.id == profileID })
      else {
        throw AgentControlError.profileNotFound(profileID)
      }
      return profile
    }

    func resolveProfile(uuidString rawProfileID: String) throws -> BrowserProfile {
      guard let profileID = Self.canonicalUUID(rawProfileID) else {
        throw AgentControlError.invalidArgument("Invalid profile UUID '\(rawProfileID)'.")
      }
      return try resolveProfile(profileID)
    }

    /// Privacy-preserving status reporting only host availability and protocol/ABI capability.
    func status() -> AgentHostStatus {
      AgentHostStatus(
        available: !isDetached && !events.runtime.isQuitting,
        protocolVersion: Self.protocolVersion,
        supportsTrustedAutomation: automationDriver.supportsTrustedAutomation,
        minimumTrustedAutomationABIMinor: AgentWindowAutomationABI.minimumABIMinor)
    }

    // MARK: - Window Operations

    func windowsList(peerKey: AgentWindowPeerKey, profileID: UUID) throws -> [AgentWindowSummary] {
      _ = try resolveProfile(profileID)
      let key = AgentSessionBindingKey(peerKey: peerKey, profileID: profileID)
      guard let controller = sessions[key], !controller.isRevoked, !controller.isClosed else {
        return []
      }
      guard !controller.store.isPrivate else {
        throw AgentControlError.privateWindowForbidden
      }
      return [Self.summary(for: controller)]
    }

    @discardableResult
    func windowsCreate(
      peerKey: AgentWindowPeerKey,
      agentDisplayName: String,
      profileID: UUID,
      permissionLevel: AgentWindowPermissionLevel = .ask,
      initialURL: String? = nil
    ) throws -> AgentWindowSummary {
      guard !isDetached, !events.runtime.isQuitting else {
        throw AgentControlError.windowUnavailable("Browser host is shutting down.")
      }
      guard !peerKey.rawValue.isEmpty else {
        throw AgentControlError.invalidArgument("Agent peer key must not be empty.")
      }
      let profile = try resolveProfile(profileID)
      let validatedURL = try initialURL.map { try AgentWindowURLPolicy.validateOpenURL($0) }
      let bindingKey = AgentSessionBindingKey(peerKey: peerKey, profileID: profile.id)

      if let existing = sessions[bindingKey], !existing.isRevoked, !existing.isClosed {
        // M4: Never overwrite an existing session's permission level from caller input on reuse.
        existing.presentWithoutStealingFocus()
        if let validatedURL, let page = pageControllers[existing.sessionID] {
          _ = try page.open(urlString: validatedURL.absoluteString, newTab: true)
        }
        return Self.summary(for: existing)
      }

      let displayName =
        agentDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? peerKey.rawValue : agentDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)

      let controller = try AgentSessionWindowController(
        events: events,
        peerKey: peerKey,
        agentDisplayName: displayName,
        profile: profile,
        permissionLevel: permissionLevel,
        initialURL: validatedURL,
        presentsWindows: presentsWindows)

      let pageController = AgentPageController(
        session: controller,
        isProfileDeleting: { [weak self] id in
          self?.deletingProfileIDs.contains(id) ?? true
        },
        automationDriver: automationDriver,
        onInteractionStateChanged: { [weak self] active in
          if active {
            self?.beginInteraction(profileID: profile.id)
          } else {
            self?.endInteraction(profileID: profile.id)
          }
        })

      sessions[bindingKey] = controller
      controllersByWindowID[controller.windowID] = controller
      pageControllers[controller.sessionID] = pageController

      controller.onStopped = { [weak self] stopped, _ in
        self?.removeSession(stopped)
      }

      return Self.summary(for: controller)
    }

    @discardableResult
    func windowsFocus(
      peerKey: AgentWindowPeerKey, profileID: UUID, windowID: String
    ) throws -> AgentWindowSummary {
      let controller = try verifiedSession(
        peerKey: peerKey, profileID: profileID, windowID: windowID)
      controller.presentWithoutStealingFocus()
      return Self.summary(for: controller)
    }

    func windowsClose(peerKey: AgentWindowPeerKey, profileID: UUID, windowID: String) throws {
      let controller = try verifiedSession(
        peerKey: peerKey, profileID: profileID, windowID: windowID)
      controller.stop(reason: .closedByAgent)
    }

    func sessionController(
      peerKey: AgentWindowPeerKey, profileID: UUID
    ) throws -> AgentSessionWindowController {
      _ = try resolveProfile(profileID)
      let key = AgentSessionBindingKey(peerKey: peerKey, profileID: profileID)
      guard let controller = sessions[key], !controller.isRevoked, !controller.isClosed else {
        throw AgentControlError.sessionNotFound(
          "No active agent window for peer '\(peerKey.rawValue)' and profile \(profileID.uuidString)."
        )
      }
      guard !controller.store.isPrivate else {
        throw AgentControlError.privateWindowForbidden
      }
      return controller
    }

    func pageController(peerKey: AgentWindowPeerKey, profileID: UUID) throws -> AgentPageController
    {
      let controller = try sessionController(peerKey: peerKey, profileID: profileID)
      guard let page = pageControllers[controller.sessionID] else {
        throw AgentControlError.sessionNotFound(
          "Page controller unavailable for session \(controller.sessionID.uuidString).")
      }
      return page
    }

    /// Convenience lookup accepting any-case profile UUID string.
    func pageController(
      peerKey: AgentWindowPeerKey, profileIDString: String
    ) throws -> AgentPageController {
      guard let profileID = Self.canonicalUUID(profileIDString) else {
        throw AgentControlError.invalidArgument("Invalid profile UUID '\(profileIDString)'.")
      }
      return try pageController(peerKey: peerKey, profileID: profileID)
    }

    // MARK: - Runtime Interception & Popup Containment

    func beginInteraction(profileID: UUID) {
      activeInteractionCounts[profileID, default: 0] += 1
    }

    func endInteraction(profileID: UUID) {
      let current = activeInteractionCounts[profileID, default: 0]
      if current <= 1 {
        activeInteractionCounts.removeValue(forKey: profileID)
      } else {
        activeInteractionCounts[profileID] = current - 1
      }
      recentInteractionDeadlines[profileID] =
        ContinuousClock.now + Self.recentInteractionGraceWindow
    }

    func hasActiveOrRecentInteraction(for profileID: UUID) -> Bool {
      if activeInteractionCounts[profileID, default: 0] > 0 {
        return true
      }
      if let deadline = recentInteractionDeadlines[profileID] {
        if ContinuousClock.now < deadline {
          return true
        }
        recentInteractionDeadlines.removeValue(forKey: profileID)
      }
      return false
    }

    /// Blocks `window.open(..., "popup,noopener")` requests originating from agent sessions
    /// so they can never escape into persistent user windows or steal focus (C2).
    func shouldBlockWindowRequest(
      profileID rawProfileID: String, type: String, userGesture: Bool,
      activeUserProfileID: UUID?
    ) -> Bool {
      guard let profileID = Self.canonicalUUID(rawProfileID) else { return false }
      let activeAgentSessions = sessions.values.filter {
        !$0.isRevoked && !$0.isClosed && $0.boundProfileID == profileID
      }
      guard !activeAgentSessions.isEmpty else { return false }
      // Block while an agent interaction is actively dispatching or just completed on this profile.
      if hasActiveOrRecentInteraction(for: profileID) {
        return true
      }
      // If an agent window for this profile is currently key, block unconditionally.
      if activeAgentSessions.contains(where: { $0.window.isKeyWindow }) {
        return true
      }
      // If no normal user browser window for this profile is active, or the request has no
      // user gesture, block so agent popups cannot spawn persistent user windows.
      if activeUserProfileID != profileID || !userGesture {
        return true
      }
      return false
    }

    /// Handles `onWindowShowRequest` for agent windows without stealing focus.
    /// Returns `true` when this host owns `windowID`.
    @discardableResult
    func handleWindowShowRequest(_ windowID: String, active: Bool) -> Bool {
      guard let controller = controllersByWindowID[windowID] else { return false }
      // Even when Chromium asks for `active == true`, never steal key focus for an agent window.
      controller.presentWithoutStealingFocus()
      return true
    }

    /// Enforces popup containment when Chromium adopts a newly opened tab.
    /// Returns `true` if the opener or target belonged to an agent window and was handled here.
    @discardableResult
    func handleNewTabWillAdopt(
      tabID: String, profileID: String, openerID: String?, urlString: String? = nil
    ) -> Bool {
      if let openerID,
        let openerWindowID = events.runtime.windowID(forTabID: openerID),
        let owner = controllersByWindowID[openerWindowID]
      {
        let targetWindowID = events.runtime.windowID(forTabID: tabID)
        _ = owner.enforcePopupContainment(
          tabID: tabID, profileID: profileID, targetWindowID: targetWindowID, urlString: urlString)
        return true
      }
      if let targetWindowID = events.runtime.windowID(forTabID: tabID),
        let targetOwner = controllersByWindowID[targetWindowID]
      {
        _ = targetOwner.enforcePopupContainment(
          tabID: tabID, profileID: profileID, targetWindowID: targetWindowID, urlString: urlString)
        return true
      }
      return false
    }

    // MARK: - Profile Deletion Barrier, Revocation & Teardown

    /// Immediately terminates all active agent sessions bound to `profileID` (for example,
    /// when AI agent control is disabled for that profile).
    @discardableResult
    func stopSessions(
      forProfileID profileID: UUID,
      reason: AgentStopReason = .profileDisabled
    ) -> Int {
      let affected = sessions.values.filter { $0.boundProfileID == profileID }
      for controller in affected {
        controller.stop(reason: reason)
        removeSession(controller)
      }
      if !sessions.values.contains(where: { $0.boundProfileID == profileID }) {
        activeInteractionCounts.removeValue(forKey: profileID)
        recentInteractionDeadlines.removeValue(forKey: profileID)
      }
      return affected.count
    }

    /// Immediately terminates active agent sessions belonging to `peerKey` (scoped to `profileID`
    /// when non-nil, or across all profiles when `nil`), such as on approval revocation.
    @discardableResult
    func stopSessions(
      forPeerKey peerKey: AgentWindowPeerKey,
      profileID: UUID? = nil,
      reason: AgentStopReason = .approvalRevoked
    ) -> Int {
      let affected = sessions.values.filter { controller in
        controller.peerKey == peerKey
          && (profileID == nil || controller.boundProfileID == profileID)
      }
      let touchedProfiles = Set(affected.map(\.boundProfileID))
      for controller in affected {
        controller.stop(reason: reason)
        removeSession(controller)
      }
      for touchedProfile in touchedProfiles {
        if !sessions.values.contains(where: { $0.boundProfileID == touchedProfile }) {
          activeInteractionCounts.removeValue(forKey: touchedProfile)
          recentInteractionDeadlines.removeValue(forKey: touchedProfile)
        }
      }
      return affected.count
    }

    func prepareForProfileDeletion(_ profileID: UUID) async {
      deletingProfileIDs.insert(profileID)
      let affected = sessions.values.filter { $0.boundProfileID == profileID }
      for controller in affected {
        await controller.prepareForProfileDeletion(profileID)
        removeSession(controller)
      }
    }

    func finishProfileDeletion(_ profileID: UUID, deleted: Bool) {
      deletingProfileIDs.remove(profileID)
    }

    func detach() {
      guard !isDetached else { return }
      isDetached = true
      let active = Array(sessions.values)
      sessions.removeAll()
      controllersByWindowID.removeAll()
      pageControllers.removeAll()
      deletingProfileIDs.removeAll()
      activeInteractionCounts.removeAll()
      recentInteractionDeadlines.removeAll()
      for controller in active {
        controller.stop(reason: .hostDetached)
      }
    }

    // MARK: - Private Helpers

    private func verifiedSession(
      peerKey: AgentWindowPeerKey, profileID: UUID, windowID: String
    ) throws -> AgentSessionWindowController {
      _ = try resolveProfile(profileID)
      let genericNotFound = AgentControlError.sessionNotFound("Agent window was not found.")
      guard let owner = controllersByWindowID[windowID],
        !owner.isRevoked,
        !owner.isClosed,
        owner.peerKey == peerKey
      else {
        throw genericNotFound
      }
      guard owner.boundProfileID == profileID else {
        throw AgentControlError.crossProfileAccessDenied(
          requestedProfileID: owner.boundProfileID, boundProfileID: profileID)
      }
      guard !owner.store.isPrivate else {
        throw AgentControlError.privateWindowForbidden
      }
      return owner
    }

    private func removeSession(_ controller: AgentSessionWindowController) {
      let key = AgentSessionBindingKey(
        peerKey: controller.peerKey, profileID: controller.boundProfileID)
      if sessions[key] === controller {
        sessions.removeValue(forKey: key)
      }
      if controllersByWindowID[controller.windowID] === controller {
        controllersByWindowID.removeValue(forKey: controller.windowID)
      }
      pageControllers.removeValue(forKey: controller.sessionID)
    }

    private static func summary(for controller: AgentSessionWindowController) -> AgentWindowSummary
    {
      AgentWindowSummary(
        sessionID: controller.sessionID,
        windowID: controller.windowID,
        peerKey: controller.peerKey.rawValue,
        agentDisplayName: controller.agentDisplayName,
        profileID: controller.boundProfileID,
        profileName: controller.boundProfile.name,
        permissionLevel: controller.permissionLevel,
        tabCount: controller.store.session.selectedSpace.tabs.count,
        isPrivate: controller.store.isPrivate)
    }
  }
#endif
