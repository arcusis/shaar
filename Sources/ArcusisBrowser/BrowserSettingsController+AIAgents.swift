// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Mac App Store sandbox forbids local CLI/MCP socket control, so this bridge
// compiles to nothing when SHAAR_APPSTORE is defined. See DistributionChannel.
#if !SHAAR_APPSTORE
  import BrowserCore
  import ChromiumBridge
  import CryptoKit
  import Foundation
  import ShaarAgentProtocol
  import SwiftUI
  import os

  /// Reference box used to bind `@MainActor` closures after two-phase initialization
  /// without capturing mutable local variables under Swift 6 strict concurrency.
  @MainActor
  private final class ClosureBox {
    var call: (@MainActor () -> Void)?
  }

  extension AIAgentPermissionLevel {
    init(protocolLevel: AgentPermissionLevel) {
      switch protocolLevel {
      case .read: self = .readOnly
      case .ask: self = .askBeforeSensitive
      case .full: self = .fullControl
      }
    }

    var protocolLevel: AgentPermissionLevel {
      switch self {
      case .readOnly: .read
      case .askBeforeSensitive: .ask
      case .fullControl: .full
      }
    }
  }

  extension AIAgentApprovalDuration {
    init(protocolLifetime: AgentApprovalLifetime) {
      switch protocolLifetime {
      case .untilQuit: self = .untilQuit
      case .always: self = .always
      }
    }

    var protocolLifetime: AgentApprovalLifetime {
      switch self {
      case .untilQuit: .untilQuit
      case .always: .always
      }
    }
  }

  extension AgentActivityEntryOutcome {
    init(protocolOutcome: AgentActivityOutcome) {
      switch protocolOutcome {
      case .allowed: self = .allowed
      case .denied: self = .denied
      case .blocked: self = .blocked
      case .error: self = .error
      case .stopped: self = .stopped
      case .paused: self = .paused
      case .revoked: self = .revoked
      }
    }
  }

  /// Live `SettingsAIAgentsStore` backed by `BrowserPreferencesStore` for per-profile
  /// opt-in and `AgentControlStore` for Keychain-verified persistent approvals.
  @MainActor
  final class LiveSettingsAIAgentsStore: SettingsAIAgentsStore {
    let engineSupported: Bool
    private let preferences: BrowserPreferencesStore
    private let controlStore: AgentControlStore
    private let now: @MainActor () -> Date
    private let onProfileEnabledChanged: (@MainActor (UUID, Bool) -> Void)?
    private let onApprovalsChanged: (@MainActor () -> Void)?

    /// Callbacks (`onProfileEnabledChanged`, `onApprovalsChanged`) are retained for the
    /// lifetime of this store; callers owning the store must capture `[weak self]` inside them.
    init(
      preferences: BrowserPreferencesStore,
      controlStore: AgentControlStore,
      engineSupported: Bool = false,
      now: @escaping @MainActor () -> Date = Date.init,
      onProfileEnabledChanged: (@MainActor (UUID, Bool) -> Void)? = nil,
      onApprovalsChanged: (@MainActor () -> Void)? = nil
    ) {
      self.preferences = preferences
      self.controlStore = controlStore
      self.engineSupported = engineSupported
      self.now = now
      self.onProfileEnabledChanged = onProfileEnabledChanged
      self.onApprovalsChanged = onApprovalsChanged
    }

    var storageWarning: String? {
      controlStore.storageWarning
    }

    func isProfileEnabled(_ profileID: UUID) -> Bool {
      guard engineSupported else { return false }
      return preferences.aiControlEnabled(for: profileID)
    }

    func setProfileEnabled(_ enabled: Bool, for profileID: UUID) throws {
      if enabled {
        guard engineSupported else {
          throw CocoaError(.featureUnsupported)
        }
        try preferences.persistAIControlEnabled(true, for: profileID)
        onProfileEnabledChanged?(profileID, true)
        return
      }

      var firstError: (any Error)?
      do {
        try preferences.persistAIControlEnabled(false, for: profileID)
      } catch {
        firstError = error
      }
      onProfileEnabledChanged?(profileID, false)

      do {
        try controlStore.disableProfile(profileID)
      } catch {
        if firstError == nil {
          firstError = error
        }
      }
      onApprovalsChanged?()

      if let firstError {
        throw firstError
      }
    }

    func approvedAgents() -> [AIAgentApprovalRecord] {
      controlStore.approvals()
        .map(Self.record(from:))
        .sorted { lhs, rhs in
          let nameOrder = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
          if nameOrder != .orderedSame {
            return nameOrder == .orderedAscending
          }
          if lhs.agentID != rhs.agentID {
            return lhs.agentID < rhs.agentID
          }
          if lhs.profileID != rhs.profileID {
            return lhs.profileID.uuidString < rhs.profileID.uuidString
          }
          return lhs.id < rhs.id
        }
    }

    func setPermissionLevel(_ level: AIAgentPermissionLevel, for approvalID: String) throws {
      guard
        let existing = controlStore.approvals().first(where: {
          Self.approvalID(for: $0) == approvalID
        })
      else {
        return
      }
      let targetLevel = level.protocolLevel
      guard existing.level != targetLevel else { return }
      let isDowngrade = !targetLevel.satisfies(existing.level)
      if !isDowngrade {
        guard engineSupported else {
          throw CocoaError(.featureUnsupported)
        }
      }
      let updated = AgentPersistentApproval(
        peerKey: existing.peerKey,
        profileID: existing.profileID,
        level: targetLevel,
        displayName: existing.displayName,
        grantedAt: existing.grantedAt,
        updatedAt: now(),
        lifetime: existing.lifetime)
      do {
        try controlStore.grantApproval(updated)
      } catch {
        if isDowngrade {
          onApprovalsChanged?()
        }
        throw error
      }
      onApprovalsChanged?()
    }

    func setApprovalDuration(_ duration: AIAgentApprovalDuration, for approvalID: String) throws {
      guard
        let existing = controlStore.approvals().first(where: {
          Self.approvalID(for: $0) == approvalID
        })
      else {
        return
      }
      let targetLifetime = duration.protocolLifetime
      guard existing.lifetime != targetLifetime else { return }
      let isDowngrade = existing.lifetime == .always && targetLifetime == .untilQuit
      if !isDowngrade {
        guard engineSupported else {
          throw CocoaError(.featureUnsupported)
        }
      }
      do {
        try controlStore.setLifetime(
          targetLifetime, peerKey: existing.peerKey, profileID: existing.profileID, now: now())
      } catch {
        if isDowngrade {
          onApprovalsChanged?()
        }
        throw error
      }
      onApprovalsChanged?()
    }

    func revokeApproval(id approvalID: String) throws {
      guard
        let existing = controlStore.approvals().first(where: {
          Self.approvalID(for: $0) == approvalID
        })
      else {
        return
      }
      do {
        try controlStore.revokeApproval(peerKey: existing.peerKey, profileID: existing.profileID)
      } catch {
        onApprovalsChanged?()
        throw error
      }
      onApprovalsChanged?()
    }

    func revokeAllApprovals() throws {
      do {
        try controlStore.revokeAllApprovals()
      } catch {
        onApprovalsChanged?()
        throw error
      }
      onApprovalsChanged?()
    }

    static func approvalID(for approval: AgentPersistentApproval) -> String {
      approvalID(peerKey: approval.peerKey, profileID: approval.profileID)
    }

    static func approvalID(peerKey: AgentPeerKey, profileID: UUID) -> String {
      let normalizedProfileID = profileID.uuidString.lowercased()
      switch peerKey {
      case .verifiedCode(let teamID, let signingID, let requirementHashHex):
        let digest = sha256Hex(
          domain: "shaar-approval-id-verified-v1",
          fields: [teamID, signingID, requirementHashHex.lowercased(), normalizedProfileID])
        return "verified:\(digest)"
      case .pairedGrant(let grantID):
        return "paired:\(grantID.uuidString.lowercased()):\(normalizedProfileID)"
      }
    }

    static func agentID(for peerKey: AgentPeerKey) -> String {
      switch peerKey {
      case .verifiedCode(let teamID, let signingID, let requirementHashHex):
        let digest = sha256Hex(
          domain: "shaar-agent-id-verified-v1",
          fields: [teamID, signingID, requirementHashHex.lowercased()])
        return "verified:\(digest)"
      case .pairedGrant(let grantID):
        return "paired:\(grantID.uuidString.lowercased())"
      }
    }

    static func trustTier(for peerKey: AgentPeerKey) -> AIAgentTrustTier {
      switch peerKey {
      case .verifiedCode: .verifiedApp
      case .pairedGrant: .localCLI
      }
    }

    static func sanitizedDisplayName(_ raw: String) -> String {
      AgentStringSanitizer.sanitize(
        raw,
        preserveNewlinesAndTabs: false,
        stripZeroWidth: true,
        collapseWhitespace: true,
        maxUTF8Bytes: AgentStringSanitizer.defaultLabelMaxUTF8Bytes)
    }

    static func record(from approval: AgentPersistentApproval) -> AIAgentApprovalRecord {
      let resolvedAgentID = agentID(for: approval.peerKey)
      let cleanedName = sanitizedDisplayName(approval.displayName)
      return AIAgentApprovalRecord(
        id: approvalID(for: approval),
        agentID: resolvedAgentID,
        displayName: cleanedName.isEmpty ? resolvedAgentID : cleanedName,
        trustTier: trustTier(for: approval.peerKey),
        profileID: approval.profileID,
        permissionLevel: AIAgentPermissionLevel(protocolLevel: approval.level),
        duration: AIAgentApprovalDuration(protocolLifetime: approval.lifetime),
        isEligibleForAlwaysApproval: AgentControlStore.isEligibleForAlwaysLifetime(approval.peerKey)
      )
    }

    private static func sha256Hex(domain: String, fields: [String]) -> String {
      var data = Data()
      appendLengthPrefixed(domain, to: &data)
      var count = UInt32(fields.count).bigEndian
      withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
      for field in fields {
        appendLengthPrefixed(field, to: &data)
      }
      let digest = SHA256.hash(data: data)
      return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func appendLengthPrefixed(_ string: String, to data: inout Data) {
      let utf8 = Data(string.utf8)
      var length = UInt64(utf8.count).bigEndian
      withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
      data.append(utf8)
    }
  }

  /// Owns the live Settings -> AI agents models backed by `BrowserPreferencesStore`,
  /// `AgentControlStore`, and `ShaarCLIPathInstaller`.
  @MainActor
  final class SettingsAIAgentsLiveBridge {
    static let defaultActivityLimit = 2_000
    private static let logger = Logger(subsystem: "com.arcusis.browser", category: "ai-control")

    let preferences: BrowserPreferencesStore
    let controlStore: AgentControlStore
    let engineSupported: Bool
    let settingsStore: LiveSettingsAIAgentsStore
    let settingsModel: SettingsAIAgentsModel
    let activityModel: AgentActivityViewModel

    private let workspace: BrowserWorkspaceStore
    private let activityLimit: Int?
    private let onActivityCleared: (@MainActor () -> Void)?
    private let onStorageWarningChanged: (@MainActor (String?) -> Void)?
    private var lastLoadedActivityEntries: [AgentActivityEntry] = []
    private var lastReportedStorageWarning: String?

    /// Non-nil when `AgentControlStore` detected tamper, rollback, symlink, or format failure.
    var storageWarning: String? {
      controlStore.storageWarning
    }

    /// External callbacks (`onProfileEnabledChanged`, `onApprovalsChanged`, `onActivityCleared`,
    /// `onStorageWarningChanged`) are retained for the lifetime of this bridge. Callers that also
    /// retain the bridge (such as `NativeBrowserHost`) must capture `[weak self]` in every
    /// callback to prevent retain cycles.
    init(
      workspace: BrowserWorkspaceStore,
      preferences: BrowserPreferencesStore,
      controlStore: AgentControlStore,
      engineSupported: Bool = false,
      cliInstaller: any ShaarCLIPathInstalling = ShaarCLIPathInstaller(),
      pasteboard: any SettingsAIAgentsPasteboard = SystemSettingsAIAgentsPasteboard(),
      refreshesCLIStatusOnAppear: Bool = true,
      activityLimit: Int? = SettingsAIAgentsLiveBridge.defaultActivityLimit,
      onProfileEnabledChanged: (@MainActor (UUID, Bool) -> Void)? = nil,
      onApprovalsChanged: (@MainActor () -> Void)? = nil,
      onActivityCleared: (@MainActor () -> Void)? = nil,
      onStorageWarningChanged: (@MainActor (String?) -> Void)? = nil
    ) {
      self.workspace = workspace
      self.preferences = preferences
      self.controlStore = controlStore
      self.engineSupported = engineSupported
      self.activityLimit = activityLimit
      self.onActivityCleared = onActivityCleared
      self.onStorageWarningChanged = onStorageWarningChanged

      let approvalsRefreshBox = ClosureBox()
      let storeAdapter = LiveSettingsAIAgentsStore(
        preferences: preferences,
        controlStore: controlStore,
        engineSupported: engineSupported,
        onProfileEnabledChanged: onProfileEnabledChanged,
        onApprovalsChanged: {
          approvalsRefreshBox.call?()
          onApprovalsChanged?()
        })
      self.settingsStore = storeAdapter

      let initialInspection: ShaarCLIInspection
      if let installer = cliInstaller as? ShaarCLIPathInstaller {
        initialInspection = ShaarCLIPathInstaller.initialLiveInspection(
          bundleURL: installer.bundleURL,
          homeDirectoryURL: installer.homeDirectoryURL,
          allowTemporaryBundlePathForTesting: installer.allowTemporaryBundlePathForTesting)
      } else {
        initialInspection = ShaarCLIPathInstaller.initialLiveInspection()
      }

      let profileIDs = workspace.workspace.catalog.profiles.map(\.id)
      self.settingsModel = SettingsAIAgentsModel(
        store: storeAdapter,
        cliInstaller: cliInstaller,
        pasteboard: pasteboard,
        initialInspection: initialInspection,
        profileIDs: profileIDs,
        refreshesCLIStatusOnAppear: refreshesCLIStatusOnAppear)

      let clearBox = ClosureBox()
      self.activityModel = AgentActivityViewModel(
        entries: [],
        onClear: {
          clearBox.call?()
        })
      approvalsRefreshBox.call = { [weak self] in
        guard let self else { return }
        self.settingsModel.syncFromStore(
          profileIDs: self.workspace.workspace.catalog.profiles.map(\.id))
        self.notifyStorageWarningIfChanged()
      }
      clearBox.call = { [weak self] in
        self?.handleClearActivity()
      }

      notifyStorageWarningIfChanged()
      reloadActivity()
    }

    /// Synchronizes profile toggles, approved agents, storage warning state, and activity entries.
    func refresh() {
      let profileIDs = workspace.workspace.catalog.profiles.map(\.id)
      settingsModel.syncFromStore(profileIDs: profileIDs)
      notifyStorageWarningIfChanged()
      reloadActivity()
    }

    /// Reloads the activity log entries from `AgentControlStore` with current profile names.
    /// Returns `true` when the log was read cleanly and `false` if reading failed.
    @discardableResult
    func reloadActivity() -> Bool {
      let profileNames = Dictionary(
        workspace.workspace.catalog.profiles.map { ($0.id, $0.name) },
        uniquingKeysWith: { first, _ in first })
      do {
        let records = try controlStore.readActivity(limit: activityLimit)
        let entries = records.map {
          Self.activityEntry(from: $0, profileNames: profileNames)
        }
        lastLoadedActivityEntries = entries
        activityModel.replaceEntries(entries)
        return true
      } catch {
        let message = error.localizedDescription
        Self.logger.error(
          "Could not read AI agent activity log: \(message, privacy: .private)")
        return false
      }
    }

    /// Builds the live configuration passed by `BrowserSettingsRoot` into `BrowserSettingsView`.
    func makeConfiguration() -> BrowserSettingsAIAgentsConfiguration {
      BrowserSettingsAIAgentsConfiguration(
        aiAgentsEngineSupported: engineSupported,
        model: settingsModel,
        activityLog: { [weak self] in
          guard let self else { return AnyView(EmptyView()) }
          return AnyView(
            Section(AgentActivityStrings.activity) {
              SettingsAIAgentsActivityView(model: self.activityModel)
                .frame(minHeight: 260, maxHeight: 360)
                .onAppear { [weak self] in
                  self?.refresh()
                }
            }
          )
        })
    }

    static func activityEntry(
      from record: AgentActivityRecord,
      profileNames: [UUID: String]
    ) -> AgentActivityEntry {
      let cleanedAgentID = LiveSettingsAIAgentsStore.sanitizedDisplayName(record.agentID)
      let cleanedAgentName = LiveSettingsAIAgentsStore.sanitizedDisplayName(
        record.agentDisplayName)
      let cleanedProfileName = record.profileID
        .flatMap { profileNames[$0] }
        .map(LiveSettingsAIAgentsStore.sanitizedDisplayName)
        .flatMap { $0.isEmpty ? nil : $0 }
      let cleanedAction = LiveSettingsAIAgentsStore.sanitizedDisplayName(record.action)
      return AgentActivityEntry(
        id: record.id,
        timestamp: record.timestamp,
        agentID: cleanedAgentID,
        agentDisplayName: cleanedAgentName.isEmpty ? cleanedAgentID : cleanedAgentName,
        profileID: record.profileID,
        profileName: cleanedProfileName,
        action: cleanedAction,
        originHost: record.originHost,
        outcome: AgentActivityEntryOutcome(protocolOutcome: record.outcome),
        errorCode: record.errorCode?.rawValue,
        durationMs: record.durationMs)
    }

    private func notifyStorageWarningIfChanged() {
      let current = controlStore.storageWarning
      guard current != lastReportedStorageWarning else { return }
      lastReportedStorageWarning = current
      onStorageWarningChanged?(current)
    }

    private func handleClearActivity() {
      let previousEntries = lastLoadedActivityEntries
      do {
        try controlStore.clearActivity()
        lastLoadedActivityEntries = []
        onActivityCleared?()
      } catch {
        let message = error.localizedDescription
        Self.logger.error(
          "Could not clear AI agent activity log: \(message, privacy: .private)")
        if !reloadActivity() {
          activityModel.replaceEntries(previousEntries)
        }
      }
    }
  }

  extension BrowserSettingsState {
    convenience init(
      workspace: BrowserWorkspaceStore,
      preferences: BrowserPreferencesStore,
      runtime: ARCChromiumRuntime? = nil,
      profileBackend: (any ProfileSettingsBackend)? = nil,
      sharedExtensions: SharedExtensionSettingsModel? = nil,
      downloadDirectorySettingsEnabled: Bool = false,
      applyDownloadDirectory: ProfileDownloadDirectoryApplier? = nil,
      removeProfileDirectory: @escaping ProfileDirectoryRemovalOperation = { directory in
        try await ProfileDataDirectoryRemoval.removeIfPresent(at: directory)
        ProfileDataDirectoryRemoval.watchForRecreation(at: directory)
      },
      aiAgentsLiveBridge: SettingsAIAgentsLiveBridge?
    ) {
      self.init(
        workspace: workspace,
        preferences: preferences,
        runtime: runtime,
        profileBackend: profileBackend,
        sharedExtensions: sharedExtensions,
        downloadDirectorySettingsEnabled: downloadDirectorySettingsEnabled,
        applyDownloadDirectory: applyDownloadDirectory,
        removeProfileDirectory: removeProfileDirectory)
      self.aiAgentsLiveBridge = aiAgentsLiveBridge
    }

    var aiAgentsEngineSupported: Bool {
      aiAgentsLiveBridge?.engineSupported ?? false
    }

    var aiAgentsConfiguration: BrowserSettingsAIAgentsConfiguration {
      if let aiAgentsLiveBridge {
        return aiAgentsLiveBridge.makeConfiguration()
      }
      return BrowserSettingsAIAgentsConfiguration(
        aiAgentsEngineSupported: false,
        model: nil,
        activityLog: nil)
    }
  }

  extension BrowserSettingsController {
    convenience init(
      workspace: BrowserWorkspaceStore,
      preferences: BrowserPreferencesStore,
      runtime: ARCChromiumRuntime? = nil,
      sharedExtensions: SharedExtensionSettingsModel? = nil,
      downloadDirectoryApplier: ProfileDownloadDirectoryApplier? = nil,
      presentation: Presentation = .visible,
      aiAgentsLiveBridge: SettingsAIAgentsLiveBridge?
    ) {
      self.init(
        workspace: workspace,
        preferences: preferences,
        runtime: runtime,
        sharedExtensions: sharedExtensions,
        downloadDirectoryApplier: downloadDirectoryApplier,
        presentation: presentation)
      state.aiAgentsLiveBridge = aiAgentsLiveBridge
    }

    func setAIAgentsLiveBridge(_ bridge: SettingsAIAgentsLiveBridge?) {
      state.aiAgentsLiveBridge = bridge
    }
  }
#endif
