// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Mac App Store sandbox forbids local CLI/MCP socket control, so this pane
// compiles to nothing when SHAAR_APPSTORE is defined. See DistributionChannel.
#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import Foundation
  import Observation
  import SwiftUI

  /// Centralized localization keys for Settings -> AI Agents.
  enum SettingsAIAgentsStrings {
    static var sectionTitle: String { SettingsL10n.string("AI Agents") }
    static var cliSectionHeader: String { SettingsL10n.string("Command line tool") }
    static var cliStatusLabel: String { SettingsL10n.string("Status") }
    static var cliStatusInstalled: String { SettingsL10n.string("Installed") }
    static var cliStatusOutdated: String { SettingsL10n.string("Update needed") }
    static var cliStatusConflict: String {
      SettingsL10n.string("Another shaar command already exists")
    }
    static var cliStatusNotInstalled: String { SettingsL10n.string("Not installed") }
    static var cliStatusBundleUnavailable: String {
      SettingsL10n.string("Command line binary unavailable in this build")
    }
    static var cliStatusMoveRequired: String {
      SettingsL10n.string("Move Shaar to Applications first")
    }
    static var addToPath: String { SettingsL10n.string("Add shaar to PATH") }
    static var removeFromPath: String { SettingsL10n.string("Remove from PATH") }
    static var appTranslocationWarning: String {
      SettingsL10n.string(
        "Move Shaar to your Applications folder and reopen it before adding shaar to PATH.")
    }
    static var diskImageWarning: String {
      SettingsL10n.string(
        "Copy Shaar from the disk image to your Applications folder and reopen it before adding shaar to PATH."
      )
    }
    static var temporaryLocationWarning: String {
      SettingsL10n.string(
        "Shaar is running from a temporary folder. Move Shaar to your Applications folder and reopen it before adding shaar to PATH."
      )
    }
    static func conflictWarning(path: String) -> String {
      SettingsL10n.format(
        "Shaar will not overwrite the existing file at %@. Remove or rename it first if you want to link Shaar there.",
        .string("\u{2066}\(path)\u{2069}"))
    }
    static var localBinPathHint: String {
      SettingsL10n.string(
        "~/.local/bin is not currently on your PATH. Add this line to your shell profile:")
    }
    static var copyCommand: String { SettingsL10n.string("Copy command") }
    static var copied: String { SettingsL10n.string("Copied") }
    static var mcpConfigLabel: String { SettingsL10n.string("MCP configuration") }
    static var copyMCPConfig: String { SettingsL10n.string("Copy MCP config") }
    static var cliInstallFailure: String {
      SettingsL10n.string("Could not add shaar to PATH. Check folder permissions and try again.")
    }
    static var cliRemoveFailure: String {
      SettingsL10n.string(
        "Could not remove shaar from PATH. Check folder permissions and try again.")
    }

    static var profilesSectionHeader: String { SettingsL10n.string("Profiles") }
    static var profilesSectionFooter: String {
      SettingsL10n.string(
        "AI agent control is off for every profile by default. Turn on only the profiles you want local agents to access."
      )
    }
    static var noProfilesAvailable: String { SettingsL10n.string("No profiles available.") }
    static var globalAndAllSitesExtensionsWarning: String {
      SettingsL10n.string(
        "Global extensions and all-sites extensions are active in this profile. Global extensions share storage across profiles, and all-sites extensions can read or change pages alongside agents."
      )
    }
    static var globalExtensionsWarning: String {
      SettingsL10n.string(
        "Global extensions are active in this profile and share storage across profiles.")
    }
    static var allSitesExtensionsWarning: String {
      SettingsL10n.string(
        "Extensions with access to all sites are active in this profile and can read or change pages alongside agents."
      )
    }

    static var approvedAgentsSectionHeader: String { SettingsL10n.string("Approved agents") }
    static var noApprovedAgents: String {
      SettingsL10n.string("No agents have been approved yet.")
    }
    static var trustTierVerifiedApp: String { SettingsL10n.string("Verified app") }
    static var trustTierLocalCLI: String { SettingsL10n.string("Local CLI / Terminal") }
    static var permissionReadOnly: String { SettingsL10n.string("Read only") }
    static var permissionAskBeforeSensitive: String {
      SettingsL10n.string("Ask before sensitive actions")
    }
    static var permissionFullControl: String { SettingsL10n.string("Full control") }
    static var permissionLevelLabel: String { SettingsL10n.string("Permission level") }
    static func permissionLevelAccessibilityLabel(agentName: String) -> String {
      SettingsL10n.format("Permission level for %@", .string(agentName))
    }
    static var approvalDurationLabel: String { SettingsL10n.string("Approval duration") }
    static func approvalDurationAccessibilityLabel(agentName: String) -> String {
      SettingsL10n.format("Approval duration for %@", .string(agentName))
    }
    static var sharedCLIBucketAlwaysWarning: String {
      SettingsL10n.string(
        "This approval persists across restarts and covers other local command line tools in this shared command line group."
      )
    }
    static var unknownProfile: String { SettingsL10n.string("Unknown profile") }
    static var revoke: String { SettingsL10n.string("Revoke") }
    static var revokeAll: String { SettingsL10n.string("Revoke all") }
    static var storeUpdateFailure: String {
      SettingsL10n.string("Could not update AI agent settings. Try again.")
    }
    static var honestLimitsFootnote: String {
      SettingsL10n.string(
        "\"Ask before sensitive actions\" cannot recognize every send or purchase button. Other software running as the same macOS user could also imitate an approved agent."
      )
    }
  }

  enum AIAgentPermissionLevel: String, CaseIterable, Identifiable, Equatable, Sendable {
    case readOnly
    case askBeforeSensitive
    case fullControl

    var id: Self { self }

    var title: String {
      switch self {
      case .readOnly: SettingsAIAgentsStrings.permissionReadOnly
      case .askBeforeSensitive: SettingsAIAgentsStrings.permissionAskBeforeSensitive
      case .fullControl: SettingsAIAgentsStrings.permissionFullControl
      }
    }
  }

  enum AIAgentApprovalDuration: String, CaseIterable, Equatable, Identifiable, Sendable {
    case untilQuit
    case always

    var id: Self { self }

    var title: String {
      switch self {
      case .untilQuit: SettingsL10n.string("Until Shaar quits")
      case .always: SettingsL10n.string("Always")
      }
    }
  }

  enum AIAgentTrustTier: String, Equatable, Sendable {
    case verifiedApp
    case localCLI

    var badgeTitle: String {
      switch self {
      case .verifiedApp: SettingsAIAgentsStrings.trustTierVerifiedApp
      case .localCLI: SettingsAIAgentsStrings.trustTierLocalCLI
      }
    }

    var symbolName: String {
      switch self {
      case .verifiedApp: "checkmark.seal.fill"
      case .localCLI: "terminal"
      }
    }
  }

  struct AIAgentApprovalRecord: Identifiable, Equatable, Sendable {
    let id: String
    let agentID: String
    let displayName: String
    let trustTier: AIAgentTrustTier
    let profileID: UUID
    var permissionLevel: AIAgentPermissionLevel
    var duration: AIAgentApprovalDuration
    let isEligibleForAlwaysApproval: Bool

    var allowedDurations: [AIAgentApprovalDuration] {
      isEligibleForAlwaysApproval ? AIAgentApprovalDuration.allCases : [.untilQuit]
    }

    /// Options displayed in the duration Picker so an ineligible record that currently holds
    /// `.always` still renders a valid tagged selection and can be downgraded to `.untilQuit`.
    var pickerDurations: [AIAgentApprovalDuration] {
      if isEligibleForAlwaysApproval || duration == .always {
        return AIAgentApprovalDuration.allCases
      }
      return [.untilQuit]
    }

    static func defaultDuration(for trustTier: AIAgentTrustTier) -> AIAgentApprovalDuration {
      switch trustTier {
      case .verifiedApp: .always
      case .localCLI: .untilQuit
      }
    }

    init(
      id: String,
      agentID: String,
      displayName: String,
      trustTier: AIAgentTrustTier,
      profileID: UUID,
      permissionLevel: AIAgentPermissionLevel,
      duration: AIAgentApprovalDuration? = nil,
      isEligibleForAlwaysApproval: Bool = true
    ) {
      self.id = id
      self.agentID = agentID
      self.displayName = displayName
      self.trustTier = trustTier
      self.profileID = profileID
      self.permissionLevel = permissionLevel
      self.isEligibleForAlwaysApproval = isEligibleForAlwaysApproval
      let defaultChoice: AIAgentApprovalDuration =
        isEligibleForAlwaysApproval ? Self.defaultDuration(for: trustTier) : .untilQuit
      self.duration = duration ?? defaultChoice
    }
  }

  struct AIAgentProfileExtensionWarning: Equatable, Sendable {
    let hasActiveGlobalExtensions: Bool
    let hasActiveAllURLsExtensions: Bool

    static let none = AIAgentProfileExtensionWarning(
      hasActiveGlobalExtensions: false, hasActiveAllURLsExtensions: false)

    var hasAnyWarning: Bool {
      hasActiveGlobalExtensions || hasActiveAllURLsExtensions
    }

    var message: String? {
      switch (hasActiveGlobalExtensions, hasActiveAllURLsExtensions) {
      case (true, true):
        SettingsAIAgentsStrings.globalAndAllSitesExtensionsWarning
      case (true, false):
        SettingsAIAgentsStrings.globalExtensionsWarning
      case (false, true):
        SettingsAIAgentsStrings.allSitesExtensionsWarning
      case (false, false):
        nil
      }
    }
  }

  /// Read-only inspection of already-loaded extension state for a profile.
  @MainActor
  enum SettingsAIAgentsExtensionAudit {
    private static let broadHostPatterns: Set<String> = [
      "<all_urls>",
      "*://*/*",
      "http://*/*",
      "https://*/*",
      "*://*/",
      "http://*/",
      "https://*/",
    ]

    static func warning(
      for profileID: UUID,
      extensionManager: ExtensionManagerModel?,
      sharedExtensions: SharedExtensionSettingsModel?
    ) -> AIAgentProfileExtensionWarning {
      let enabledExtensions = (extensionManager?.extensions ?? []).filter(\.enabled)
      let hasGlobalFromCatalog =
        sharedExtensions?.rows.contains { $0.profiles[profileID]?.enabled == true } ?? false
      let hasGlobalFromManager = enabledExtensions.contains {
        sharedExtensions?.isGlobal($0.id) == true
      }
      let hasAllURLs = enabledExtensions.contains { item in
        if ExtensionSiteAccess.recognized(item.siteAccess) == .onAllSites {
          return true
        }
        return item.hostPermissions.contains(where: isBroadHostPattern)
      }
      return AIAgentProfileExtensionWarning(
        hasActiveGlobalExtensions: hasGlobalFromCatalog || hasGlobalFromManager,
        hasActiveAllURLsExtensions: hasAllURLs)
    }

    static func isBroadHostPattern(_ pattern: String) -> Bool {
      let normalized = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      return broadHostPatterns.contains(normalized)
    }
  }

  /// Backing store protocol for profile enablement and approved agent permissions.
  @MainActor
  protocol SettingsAIAgentsStore: AnyObject {
    var storageWarning: String? { get }
    func isProfileEnabled(_ profileID: UUID) -> Bool
    func setProfileEnabled(_ enabled: Bool, for profileID: UUID) throws
    func approvedAgents() -> [AIAgentApprovalRecord]
    func setPermissionLevel(_ level: AIAgentPermissionLevel, for approvalID: String) throws
    func setApprovalDuration(_ duration: AIAgentApprovalDuration, for id: String) throws
    func revokeApproval(id approvalID: String) throws
    func revokeAllApprovals() throws
  }

  extension SettingsAIAgentsStore {
    var storageWarning: String? { nil }
  }

  /// In-memory store with every profile disabled by default.
  @MainActor
  final class InMemorySettingsAIAgentsStore: SettingsAIAgentsStore {
    var storageWarning: String?
    private var enabledProfiles: Set<UUID>
    private var approvals: [AIAgentApprovalRecord]

    init(
      enabledProfiles: Set<UUID> = [],
      approvals: [AIAgentApprovalRecord] = [],
      storageWarning: String? = nil
    ) {
      self.enabledProfiles = enabledProfiles
      self.approvals = approvals
      self.storageWarning = storageWarning
    }

    func isProfileEnabled(_ profileID: UUID) -> Bool {
      enabledProfiles.contains(profileID)
    }

    func setProfileEnabled(_ enabled: Bool, for profileID: UUID) throws {
      if enabled {
        enabledProfiles.insert(profileID)
      } else {
        enabledProfiles.remove(profileID)
      }
    }

    func approvedAgents() -> [AIAgentApprovalRecord] {
      approvals
    }

    func setPermissionLevel(_ level: AIAgentPermissionLevel, for approvalID: String) throws {
      guard let index = approvals.firstIndex(where: { $0.id == approvalID }) else { return }
      approvals[index].permissionLevel = level
    }

    func setApprovalDuration(_ duration: AIAgentApprovalDuration, for id: String) throws {
      guard let index = approvals.firstIndex(where: { $0.id == id }) else { return }
      if duration == .always, !approvals[index].isEligibleForAlwaysApproval {
        throw CocoaError(.featureUnsupported)
      }
      approvals[index].duration = duration
    }

    func revokeApproval(id approvalID: String) throws {
      approvals.removeAll { $0.id == approvalID }
    }

    func revokeAllApprovals() throws {
      approvals.removeAll()
    }
  }

  @MainActor
  protocol SettingsAIAgentsPasteboard: AnyObject {
    func copy(_ string: String)
  }

  @MainActor
  final class SystemSettingsAIAgentsPasteboard: SettingsAIAgentsPasteboard {
    func copy(_ string: String) {
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.setString(string, forType: .string)
    }
  }

  @MainActor
  final class NoOpSettingsAIAgentsPasteboard: SettingsAIAgentsPasteboard {
    private(set) var copiedStrings: [String] = []
    func copy(_ string: String) {
      copiedStrings.append(string)
    }
  }

  @MainActor @Observable
  final class SettingsAIAgentsModel {
    enum StoreErrorSection: Equatable, Sendable {
      case profiles
      case approvals
    }

    private let store: any SettingsAIAgentsStore
    private let cliInstaller: any ShaarCLIPathInstalling
    private let pasteboard: any SettingsAIAgentsPasteboard
    let refreshesCLIStatusOnAppear: Bool
    var extensionWarningOverride: (@MainActor (UUID) -> AIAgentProfileExtensionWarning)?

    private(set) var cliInspection: ShaarCLIInspection
    private(set) var hasCompletedInitialCLIRefresh: Bool
    private var activeCLIMutations = 0
    private(set) var cliError: String?
    private(set) var storeError: String?
    private(set) var storeErrorSection: StoreErrorSection?
    private(set) var storageWarning: String?
    private(set) var copiedPathHint = false
    private(set) var copiedMCPConfig = false
    private(set) var approvedAgents: [AIAgentApprovalRecord] = []
    private(set) var storeRevision = 0
    @ObservationIgnored private var cliRequestID = UUID()

    var isWorkingOnCLI: Bool { activeCLIMutations > 0 }

    init(
      store: any SettingsAIAgentsStore = InMemorySettingsAIAgentsStore(),
      cliInstaller: any ShaarCLIPathInstalling = PassiveShaarCLIPathInstaller(),
      pasteboard: any SettingsAIAgentsPasteboard = SystemSettingsAIAgentsPasteboard(),
      initialInspection: ShaarCLIInspection = ShaarCLIPathInstaller.passiveInspection(),
      profileIDs: [UUID] = [],
      refreshesCLIStatusOnAppear: Bool = false
    ) {
      self.store = store
      self.cliInstaller = cliInstaller
      self.pasteboard = pasteboard
      self.cliInspection = initialInspection
      self.refreshesCLIStatusOnAppear = refreshesCLIStatusOnAppear
      self.hasCompletedInitialCLIRefresh = !refreshesCLIStatusOnAppear
      syncFromStore(profileIDs: profileIDs)
    }

    /// Passive model with zero filesystem or clipboard side effects for previews and tests.
    static func passive(profileIDs: [UUID] = []) -> SettingsAIAgentsModel {
      SettingsAIAgentsModel(
        store: InMemorySettingsAIAgentsStore(),
        cliInstaller: PassiveShaarCLIPathInstaller(),
        pasteboard: NoOpSettingsAIAgentsPasteboard(),
        initialInspection: ShaarCLIPathInstaller.passiveInspection(),
        profileIDs: profileIDs,
        refreshesCLIStatusOnAppear: false)
    }

    /// Live model wired to the real non-root PATH installer and system pasteboard.
    static func live(
      store: any SettingsAIAgentsStore,
      cliInstaller: any ShaarCLIPathInstalling = ShaarCLIPathInstaller(),
      profileIDs: [UUID] = []
    ) -> SettingsAIAgentsModel {
      let initialInspection: ShaarCLIInspection
      if let installer = cliInstaller as? ShaarCLIPathInstaller {
        initialInspection = ShaarCLIPathInstaller.initialLiveInspection(
          bundleURL: installer.bundleURL,
          homeDirectoryURL: installer.homeDirectoryURL,
          allowTemporaryBundlePathForTesting: installer.allowTemporaryBundlePathForTesting)
      } else {
        initialInspection = ShaarCLIPathInstaller.initialLiveInspection()
      }
      return SettingsAIAgentsModel(
        store: store,
        cliInstaller: cliInstaller,
        pasteboard: SystemSettingsAIAgentsPasteboard(),
        initialInspection: initialInspection,
        profileIDs: profileIDs,
        refreshesCLIStatusOnAppear: true)
    }

    var canInstallCLI: Bool {
      guard hasCompletedInitialCLIRefresh, !isWorkingOnCLI else { return false }
      switch cliInspection.status {
      case .notInstalled, .outdated:
        return true
      case .installed, .conflict, .bundleUnavailable, .moveToApplicationsRequired:
        return false
      }
    }

    var canRemoveCLI: Bool {
      hasCompletedInitialCLIRefresh && !isWorkingOnCLI && cliInspection.hasRemovableShaarSymlink
    }

    var canCopyMCPConfig: Bool {
      guard hasCompletedInitialCLIRefresh else { return false }
      switch cliInspection.status {
      case .moveToApplicationsRequired, .bundleUnavailable:
        return false
      case .installed, .outdated, .conflict, .notInstalled:
        return true
      }
    }

    var cliStatusSummary: String {
      switch cliInspection.status {
      case .installed:
        SettingsAIAgentsStrings.cliStatusInstalled
      case .outdated:
        SettingsAIAgentsStrings.cliStatusOutdated
      case .conflict:
        SettingsAIAgentsStrings.cliStatusConflict
      case .notInstalled:
        SettingsAIAgentsStrings.cliStatusNotInstalled
      case .bundleUnavailable:
        SettingsAIAgentsStrings.cliStatusBundleUnavailable
      case .moveToApplicationsRequired:
        SettingsAIAgentsStrings.cliStatusMoveRequired
      }
    }

    var cliStatusPath: String? {
      switch cliInspection.status {
      case .installed(let path), .outdated(let path, _), .conflict(let path):
        path
      case .notInstalled, .bundleUnavailable, .moveToApplicationsRequired:
        nil
      }
    }

    func syncFromStore(profileIDs: [UUID] = []) {
      _ = profileIDs
      approvedAgents = store.approvedAgents()
      storageWarning = store.storageWarning
      storeRevision &+= 1
    }

    func isProfileEnabled(_ profileID: UUID) -> Bool {
      _ = storeRevision
      return store.isProfileEnabled(profileID)
    }

    func setProfileEnabled(_ enabled: Bool, for profileID: UUID) {
      do {
        try store.setProfileEnabled(enabled, for: profileID)
        approvedAgents = store.approvedAgents()
        storageWarning = store.storageWarning
        storeRevision &+= 1
        storeError = nil
        storeErrorSection = nil
      } catch {
        approvedAgents = store.approvedAgents()
        storageWarning = store.storageWarning
        storeRevision &+= 1
        storeError = SettingsAIAgentsStrings.storeUpdateFailure
        storeErrorSection = .profiles
      }
    }

    func setPermissionLevel(_ level: AIAgentPermissionLevel, for approvalID: String) {
      do {
        try store.setPermissionLevel(level, for: approvalID)
        approvedAgents = store.approvedAgents()
        storageWarning = store.storageWarning
        storeRevision &+= 1
        storeError = nil
        storeErrorSection = nil
      } catch {
        approvedAgents = store.approvedAgents()
        storageWarning = store.storageWarning
        storeRevision &+= 1
        storeError = SettingsAIAgentsStrings.storeUpdateFailure
        storeErrorSection = .approvals
      }
    }

    func setApprovalDuration(_ duration: AIAgentApprovalDuration, for id: String) {
      do {
        try store.setApprovalDuration(duration, for: id)
        approvedAgents = store.approvedAgents()
        storageWarning = store.storageWarning
        storeRevision &+= 1
        storeError = nil
        storeErrorSection = nil
      } catch {
        approvedAgents = store.approvedAgents()
        storageWarning = store.storageWarning
        storeRevision &+= 1
        storeError = SettingsAIAgentsStrings.storeUpdateFailure
        storeErrorSection = .approvals
      }
    }

    func revokeApproval(id approvalID: String) {
      do {
        try store.revokeApproval(id: approvalID)
        approvedAgents = store.approvedAgents()
        storageWarning = store.storageWarning
        storeRevision &+= 1
        storeError = nil
        storeErrorSection = nil
      } catch {
        approvedAgents = store.approvedAgents()
        storageWarning = store.storageWarning
        storeRevision &+= 1
        storeError = SettingsAIAgentsStrings.storeUpdateFailure
        storeErrorSection = .approvals
      }
    }

    func revokeAllApprovals() {
      do {
        try store.revokeAllApprovals()
        approvedAgents = store.approvedAgents()
        storageWarning = store.storageWarning
        storeRevision &+= 1
        storeError = nil
        storeErrorSection = nil
      } catch {
        approvedAgents = store.approvedAgents()
        storageWarning = store.storageWarning
        storeRevision &+= 1
        storeError = SettingsAIAgentsStrings.storeUpdateFailure
        storeErrorSection = .approvals
      }
    }

    func refreshCLIStatus() async {
      guard !isWorkingOnCLI else { return }
      let request = UUID()
      cliRequestID = request
      let inspection = await cliInstaller.inspect()
      guard !isWorkingOnCLI, cliRequestID == request, !Task.isCancelled else { return }
      applyInspection(inspection)
    }

    func installCLI() async {
      guard !isWorkingOnCLI else { return }
      let request = UUID()
      cliRequestID = request
      activeCLIMutations += 1
      cliError = nil
      defer { activeCLIMutations = max(0, activeCLIMutations - 1) }
      do {
        let inspection = try await cliInstaller.install()
        guard cliRequestID == request, !Task.isCancelled else { return }
        applyInspection(inspection)
      } catch is CancellationError {
        return
      } catch {
        guard cliRequestID == request else { return }
        cliError = SettingsAIAgentsStrings.cliInstallFailure
        let refreshed = await cliInstaller.inspect()
        if cliRequestID == request {
          applyInspection(refreshed)
        }
      }
    }

    func removeCLI() async {
      guard !isWorkingOnCLI else { return }
      let request = UUID()
      cliRequestID = request
      activeCLIMutations += 1
      cliError = nil
      defer { activeCLIMutations = max(0, activeCLIMutations - 1) }
      do {
        let inspection = try await cliInstaller.remove()
        guard cliRequestID == request, !Task.isCancelled else { return }
        applyInspection(inspection)
      } catch is CancellationError {
        return
      } catch {
        guard cliRequestID == request else { return }
        cliError = SettingsAIAgentsStrings.cliRemoveFailure
        let refreshed = await cliInstaller.inspect()
        if cliRequestID == request {
          applyInspection(refreshed)
        }
      }
    }

    func copyShellPathSnippet() {
      pasteboard.copy(cliInspection.shellPathSnippet)
      copiedPathHint = true
    }

    func copyMCPConfigJSON() {
      guard canCopyMCPConfig else { return }
      pasteboard.copy(cliInspection.mcpConfigJSON)
      copiedMCPConfig = true
    }

    func extensionWarning(
      for profileID: UUID,
      extensionManager: ExtensionManagerModel?,
      sharedExtensions: SharedExtensionSettingsModel?
    ) -> AIAgentProfileExtensionWarning {
      if let extensionWarningOverride {
        return extensionWarningOverride(profileID)
      }
      return SettingsAIAgentsExtensionAudit.warning(
        for: profileID, extensionManager: extensionManager, sharedExtensions: sharedExtensions)
    }

    private func applyInspection(_ inspection: ShaarCLIInspection) {
      cliInspection = inspection
      hasCompletedInitialCLIRefresh = true
      copiedPathHint = false
      copiedMCPConfig = false
    }
  }

  /// Settings -> AI agents.
  struct SettingsAIAgentsPane<ActivityLog: View>: View {
    let profiles: [BrowserSettingsProfile]
    let model: SettingsAIAgentsModel
    let sharedExtensions: SharedExtensionSettingsModel?
    let extensionManager: (UUID) -> ExtensionManagerModel?
    private let activityLog: (@MainActor () -> ActivityLog)?

    init(
      profiles: [BrowserSettingsProfile],
      model: SettingsAIAgentsModel,
      sharedExtensions: SharedExtensionSettingsModel? = nil,
      extensionManager: @escaping (UUID) -> ExtensionManagerModel? = { _ in nil },
      @ViewBuilder activityLog: @escaping @MainActor () -> ActivityLog
    ) {
      self.profiles = profiles
      self.model = model
      self.sharedExtensions = sharedExtensions
      self.extensionManager = extensionManager
      self.activityLog = activityLog
    }

    var body: some View {
      Form {
        cliSection
        profilesSection
        approvedAgentsSection
        if let activityLog {
          activityLog()
        }
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .task(id: profiles.map(\.id)) {
        model.syncFromStore(profileIDs: profiles.map(\.id))
        if model.refreshesCLIStatusOnAppear {
          await model.refreshCLIStatus()
        }
      }
    }

    private var cliSection: some View {
      Section(SettingsAIAgentsStrings.cliSectionHeader) {
        LabeledContent(SettingsAIAgentsStrings.cliStatusLabel) {
          VStack(alignment: .trailing, spacing: 2) {
            Text(model.cliStatusSummary)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.trailing)
              .fixedSize(horizontal: false, vertical: true)
            if let path = model.cliStatusPath {
              Text(verbatim: path)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .environment(\.layoutDirection, .leftToRight)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("settings.agentControl.cliStatus")
        }

        HStack(spacing: 10) {
          Button(SettingsAIAgentsStrings.addToPath) {
            Task { await model.installCLI() }
          }
          .disabled(!model.canInstallCLI)
          .accessibilityIdentifier("settings.agentControl.installCLI")

          Button(SettingsAIAgentsStrings.removeFromPath) {
            Task { await model.removeCLI() }
          }
          .disabled(!model.canRemoveCLI)
          .accessibilityIdentifier("settings.agentControl.removeCLI")
        }

        if case .moveToApplicationsRequired(_, let reason) = model.cliInspection.status {
          warningCallout(moveWarningText(for: reason))
            .accessibilityIdentifier("settings.agentControl.moveWarning")
        }

        if case .conflict(let path) = model.cliInspection.status {
          warningCallout(SettingsAIAgentsStrings.conflictWarning(path: path))
            .accessibilityIdentifier("settings.agentControl.conflictWarning")
        }

        if model.cliInspection.needsLocalBinPathHint {
          VStack(alignment: .leading, spacing: 6) {
            Text(SettingsAIAgentsStrings.localBinPathHint)
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
              Text(verbatim: model.cliInspection.shellPathSnippet)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .environment(\.layoutDirection, .leftToRight)
                .fixedSize(horizontal: false, vertical: true)
              Spacer(minLength: 0)
              Button(
                model.copiedPathHint
                  ? SettingsAIAgentsStrings.copied
                  : SettingsAIAgentsStrings.copyCommand
              ) {
                model.copyShellPathSnippet()
              }
              .controlSize(.small)
              .accessibilityIdentifier("settings.agentControl.copyPathHint")
            }
            .padding(8)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
          }
          .accessibilityIdentifier("settings.agentControl.pathHint")
        }

        if let cliError = model.cliError {
          Text(cliError)
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.agentControl.cliError")
        }

        LabeledContent(SettingsAIAgentsStrings.mcpConfigLabel) {
          Button(
            model.copiedMCPConfig
              ? SettingsAIAgentsStrings.copied
              : SettingsAIAgentsStrings.copyMCPConfig
          ) {
            model.copyMCPConfigJSON()
          }
          .disabled(!model.canCopyMCPConfig)
          .accessibilityIdentifier("settings.agentControl.copyMCPConfig")
        }
      }
    }

    private func moveWarningText(for reason: ShaarCLIMoveReason) -> String {
      switch reason {
      case .appTranslocation:
        SettingsAIAgentsStrings.appTranslocationWarning
      case .diskImageVolume:
        SettingsAIAgentsStrings.diskImageWarning
      case .temporaryLocation:
        SettingsAIAgentsStrings.temporaryLocationWarning
      }
    }

    private var profilesSection: some View {
      Section {
        if profiles.isEmpty {
          Text(SettingsAIAgentsStrings.noProfilesAvailable)
            .foregroundStyle(.secondary)
        } else {
          ForEach(profiles) { profile in
            profileRow(profile)
          }
        }

        if model.storeErrorSection == .profiles, let storeError = model.storeError {
          Text(storeError)
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.agentControl.profileStoreError")
        }
      } header: {
        Text(SettingsAIAgentsStrings.profilesSectionHeader)
      } footer: {
        Text(SettingsAIAgentsStrings.profilesSectionFooter)
          .fixedSize(horizontal: false, vertical: true)
      }
    }

    private func profileRow(_ profile: BrowserSettingsProfile) -> some View {
      let warning = model.extensionWarning(
        for: profile.id,
        extensionManager: extensionManager(profile.id),
        sharedExtensions: sharedExtensions)
      return VStack(alignment: .leading, spacing: 6) {
        Toggle(isOn: profileToggleBinding(for: profile.id)) {
          HStack(spacing: 10) {
            ProfileBadge(color: profile.color.rgb, symbol: profile.symbol, size: 24)
            VStack(alignment: .leading, spacing: 1) {
              Text(profile.name).lineLimit(1)
              if let account = profile.accounts.identityAccount {
                Text(verbatim: account.email)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
                  .environment(\.layoutDirection, .leftToRight)
              }
            }
          }
        }
        .accessibilityIdentifier("settings.agentControl.profile.\(profile.id.uuidString)")

        if let message = warning.message {
          warningCallout(message)
            .accessibilityIdentifier(
              "settings.agentControl.profile.\(profile.id.uuidString).extensionWarning")
        }
      }
    }

    private var approvedAgentsSection: some View {
      Section {
        if let storageWarning = model.storageWarning, !storageWarning.isEmpty {
          warningCallout(storageWarning)
            .accessibilityIdentifier("settings.agentControl.storageWarning")
        }

        if model.approvedAgents.isEmpty {
          Text(SettingsAIAgentsStrings.noApprovedAgents)
            .foregroundStyle(.secondary)
        } else {
          ForEach(model.approvedAgents) { record in
            approvedAgentRow(record)
          }
        }

        if model.storeErrorSection == .approvals, let storeError = model.storeError {
          Text(storeError)
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.agentControl.storeError")
        }

        HStack {
          Spacer()
          Button(SettingsAIAgentsStrings.revokeAll, role: .destructive) {
            model.revokeAllApprovals()
          }
          .disabled(model.approvedAgents.isEmpty)
          .accessibilityIdentifier("settings.agentControl.revokeAll")
        }
      } header: {
        Text(SettingsAIAgentsStrings.approvedAgentsSectionHeader)
      } footer: {
        Text(SettingsAIAgentsStrings.honestLimitsFootnote)
          .fixedSize(horizontal: false, vertical: true)
      }
    }

    private func approvedAgentRow(_ record: AIAgentApprovalRecord) -> some View {
      let profile = profiles.first(where: { $0.id == record.profileID })
      return VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Text(verbatim: record.displayName)
            .fontWeight(.medium)
            .lineLimit(1)
          trustTierBadge(record.trustTier)
          Spacer(minLength: 0)
          HStack(spacing: 5) {
            ProfileBadge(
              color: profile?.color.rgb,
              symbol: profile?.symbol ?? BrowserProfile.defaultSymbol,
              size: 16)
            Text(profile?.name ?? SettingsAIAgentsStrings.unknownProfile)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }

        HStack(spacing: 10) {
          Picker(
            SettingsAIAgentsStrings.permissionLevelLabel,
            selection: permissionLevelBinding(for: record)
          ) {
            ForEach(AIAgentPermissionLevel.allCases) { level in
              Text(level.title).tag(level)
            }
          }
          .labelsHidden()
          .accessibilityLabel(
            SettingsAIAgentsStrings.permissionLevelAccessibilityLabel(
              agentName: record.displayName))

          Picker(
            SettingsAIAgentsStrings.approvalDurationLabel,
            selection: approvalDurationBinding(for: record)
          ) {
            ForEach(record.pickerDurations) { duration in
              Text(duration.title).tag(duration)
            }
          }
          .labelsHidden()
          .disabled(!record.isEligibleForAlwaysApproval && record.duration == .untilQuit)
          .accessibilityLabel(
            SettingsAIAgentsStrings.approvalDurationAccessibilityLabel(
              agentName: record.displayName)
          )
          .accessibilityIdentifier("settings.agentControl.agent.\(record.id).duration")

          Spacer(minLength: 0)

          Button(SettingsAIAgentsStrings.revoke, role: .destructive) {
            model.revokeApproval(id: record.id)
          }
          .accessibilityIdentifier("settings.agentControl.agent.\(record.id).revoke")
        }

        if record.trustTier == .localCLI && record.duration == .always {
          warningCallout(SettingsAIAgentsStrings.sharedCLIBucketAlwaysWarning)
            .accessibilityIdentifier("settings.agentControl.agent.\(record.id).durationWarning")
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("settings.agentControl.agent.\(record.id)")
    }

    private func trustTierBadge(_ tier: AIAgentTrustTier) -> some View {
      let tint: Color = tier == .verifiedApp ? .green : .secondary
      return Label(tier.badgeTitle, systemImage: tier.symbolName)
        .font(.caption)
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.12), in: Capsule())
    }

    private func warningCallout(_ message: String) -> some View {
      HStack(alignment: .top, spacing: 6) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
          .font(.caption)
          .padding(.top, 1)
        Text(message)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }

    private func profileToggleBinding(for profileID: UUID) -> Binding<Bool> {
      Binding(
        get: { model.isProfileEnabled(profileID) },
        set: { model.setProfileEnabled($0, for: profileID) })
    }

    private func permissionLevelBinding(for record: AIAgentApprovalRecord)
      -> Binding<AIAgentPermissionLevel>
    {
      Binding(
        get: {
          _ = model.storeRevision
          return model.approvedAgents.first(where: { $0.id == record.id })?.permissionLevel
            ?? record.permissionLevel
        },
        set: { model.setPermissionLevel($0, for: record.id) })
    }

    private func approvalDurationBinding(for record: AIAgentApprovalRecord)
      -> Binding<AIAgentApprovalDuration>
    {
      Binding(
        get: {
          _ = model.storeRevision
          return model.approvedAgents.first(where: { $0.id == record.id })?.duration
            ?? record.duration
        },
        set: { newDuration in
          let current =
            model.approvedAgents.first(where: { $0.id == record.id })?.duration ?? record.duration
          guard newDuration != current else { return }
          model.setApprovalDuration(newDuration, for: record.id)
        })
    }
  }

  extension SettingsAIAgentsPane where ActivityLog == EmptyView {
    init(
      profiles: [BrowserSettingsProfile],
      model: SettingsAIAgentsModel,
      sharedExtensions: SharedExtensionSettingsModel? = nil,
      extensionManager: @escaping (UUID) -> ExtensionManagerModel? = { _ in nil }
    ) {
      self.profiles = profiles
      self.model = model
      self.sharedExtensions = sharedExtensions
      self.extensionManager = extensionManager
      self.activityLog = nil
    }
  }
#endif
