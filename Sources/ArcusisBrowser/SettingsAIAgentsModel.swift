// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Observation
  import ShaarAgentProtocol

  /// What Settings shows about AI control, and what the user changes there.
  ///
  /// `AgentControlStore` decides what counts. This is only a copy of it that views can observe, and
  /// it is read again after every change.
  @MainActor @Observable
  final class SettingsAIAgentsModel {
    /// An agent the user stopped, and what it may do again once the user allows it.
    struct StoppedAgent: Equatable {
      let stop: AgentUserStop
      /// A program that connected several times can have several.
      let permissions: [AgentApproval]
      /// Another stop covers the same program, so allowing only this one changes nothing for it.
      let isCoveredTwice: Bool

      var key: AgentApprovalKey {
        AgentApprovalKey(peerKey: stop.peerKey, profileID: stop.profileID)
      }
    }

    /// Only `askToStartAgain` makes one, so nothing starts again without asking.
    struct StartAgainQuestion {
      fileprivate init() {}
    }

    private(set) var problem: AgentControlProblem?
    private(set) var unsavedChangesText: String?
    private(set) var permissions: [AgentApproval] = []
    private(set) var stoppedAgents: [StoppedAgent] = []
    private(set) var profilesTurnedOn: Set<UUID> = []
    /// Set if the last change failed and neither of the texts above says so.
    private(set) var failureText: String?
    private(set) var startAgainQuestion: StartAgainQuestion?

    /// Runs after every change, also after one that could not be saved.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private var profileIDs: [UUID] = []
    private let store: AgentControlStore

    init(store: AgentControlStore) {
      self.store = store
      refresh()
    }

    /// Reads what is saved again. Settings calls this when the page opens.
    func reload(profileIDs: [UUID]) {
      self.profileIDs = profileIDs
      tryAgain()
    }

    func tryAgain() {
      change { store.reload() }
    }

    // MARK: - Profiles

    func setOn(_ isOn: Bool, in profileID: UUID) {
      change {
        if isOn {
          try store.turnOn(in: profileID)
        } else {
          try store.turnOff(in: profileID)
        }
      }
    }

    /// Before the data of a profile is deleted. It stays off if the profile is not deleted after all.
    /// This also counts if the saved settings can only be read again while the data is deleted.
    func turnOffBeforeDeletion(of profileID: UUID) {
      setOn(false, in: profileID)
    }

    func forgetDeletedProfile(_ profileID: UUID) {
      change { try store.deleteProfile(profileID) }
    }

    // MARK: - Permissions

    /// "Always" is only possible for our own tool, and only if no other program can change what is
    /// saved.
    func lifetimes(for permission: AgentApproval) -> [AgentApprovalLifetime] {
      let mayStay = store.keepsPermissions && permission.peerKey.isSharedCLIBucket
      return mayStay ? AgentApprovalLifetime.allCases : [.untilQuit]
    }

    func setLevel(_ level: AgentPermissionLevel, for key: AgentApprovalKey) {
      update(key) { $0.level = level }
    }

    func setLifetime(_ lifetime: AgentApprovalLifetime, for key: AgentApprovalKey) {
      update(key) { $0.lifetime = lifetime }
    }

    /// Changes only a permission that still counts. The page could show one that ended meanwhile, and
    /// another copy of Shaar could have removed or lowered it.
    private func update(_ key: AgentApprovalKey, _ edit: (inout AgentApproval) -> Void) {
      change {
        store.reload()
        guard let current = store.approval(for: key) else { return }
        var edited = current
        edit(&edited)
        if edited != current { try store.allow(edited) }
      }
    }

    func remove(_ key: AgentApprovalKey) {
      change { try store.forget(key) }
    }

    /// Also the permissions of stopped agents. They stay stopped.
    func removeAll() {
      change { try store.forgetAll() }
    }

    func allowAgain(_ key: AgentApprovalKey) {
      change { try store.letBackIn(key) }
    }

    // MARK: - Starting again

    func askToStartAgain() {
      startAgainQuestion = StartAgainQuestion()
    }

    func closeStartAgainQuestion() {
      startAgainQuestion = nil
    }

    func startAgain(_ answered: StartAgainQuestion) {
      startAgainQuestion = nil
      change { try store.startAgain() }
    }

    // MARK: - Reading the store

    private func change(_ body: () throws -> Void) {
      let earlierProblem = store.problem
      failureText = nil
      do {
        try body()
      } catch {
        failureText = failureText(for: error, unless: earlierProblem)
      }
      refresh()
      onChange()
    }

    private func failureText(for error: any Error, unless earlier: AgentControlProblem?) -> String?
    {
      if case .cannotLock = error as? AgentControlProblem {
        return (error as? AgentControlProblem)?.text
      }
      // The user said something else meanwhile, and that counts.
      if case .takenBack = error as? AgentControlStoreError { return nil }
      guard store.problem == earlier, !store.hasUnsavedChanges else { return nil }
      return SettingsL10n.string("This could not be saved. Try again.")
    }

    /// Call this when something else changed the store.
    func refresh() {
      problem = store.problem
      unsavedChangesText = store.unsavedChangesText
      profilesTurnedOn = Set(profileIDs.filter(store.isOn))
      permissions = store.approvals().sorted { $0.settingsName < $1.settingsName }
      let paused = store.approvalsOfStoppedAgents()
      let stops = store.stops.sorted { $0.settingsName < $1.settingsName }
      stoppedAgents = stops.map { stop in
        StoppedAgent(
          stop: stop, permissions: paused.filter(stop.covers),
          isCoveredTwice: stops.contains { $0 != stop && $0.covers(stop) })
      }
    }
  }

  extension AgentControlProblem {
    enum Repair { case startAgain, tryAgain }

    /// What the user can do about it here. An entry of a newer Shaar is never replaced.
    var repair: Repair? {
      switch self {
      case .damaged: .startAgain
      case .locked, .refused, .inTheWay, .cannotLock: .tryAgain
      case .newer, .notAvailable: nil
      }
    }
  }

  extension AgentPeerKey {
    /// A program can call itself anything, also like our tool. So our tool has a fixed name here,
    /// and the badge says which one is ours.
    static func settingsName(saved: String, isOurTool: Bool) -> String {
      guard !isOurTool else { return SettingsL10n.string("shaar command") }
      let name = AgentStringSanitizer.sanitizeLabel(saved)
      return name.isEmpty ? SettingsL10n.string("Program without a name") : name
    }

    /// The trust is what was proven when it was saved. The program is checked again whenever it
    /// connects, so this says nothing about today.
    static func settingsBadge(isOurTool: Bool, trust: AgentTrustTier) -> String {
      if isOurTool { return SettingsL10n.string("Part of Shaar") }
      return SettingsL10n.string(
        trust == .verifiedTeamApp
          ? "Was signed by a developer known to Apple" : "Unverified local tool")
    }
  }

  extension AgentApproval {
    var settingsName: String {
      AgentPeerKey.settingsName(saved: displayName, isOurTool: peerKey.isSharedCLIBucket)
    }
    var settingsBadge: String {
      AgentPeerKey.settingsBadge(isOurTool: peerKey.isSharedCLIBucket, trust: trustTier)
    }
  }

  extension AgentUserStop {
    var settingsName: String {
      AgentPeerKey.settingsName(saved: displayName, isOurTool: peerKey.isSharedCLIBucket)
    }
    var settingsBadge: String {
      AgentPeerKey.settingsBadge(isOurTool: peerKey.isSharedCLIBucket, trust: trustTier)
    }

    /// Our tool and an app with a proven name are recognized by their signature too.
    var limitText: String? {
      guard !peerKey.isSharedCLIBucket, trustTier != .verifiedTeamApp else { return nil }
      return SettingsL10n.string(
        "Shaar recognizes this app by its place and its code. If both change at once, it can ask you again."
      )
    }
  }

  extension AgentPermissionLevel {
    var settingsTitle: String {
      switch self {
      case .read: SettingsL10n.string("Read only")
      case .ask: SettingsL10n.string("Ask before sensitive actions")
      case .full: SettingsL10n.string("Full control")
      }
    }
  }

  extension AgentApprovalLifetime {
    var settingsTitle: String {
      switch self {
      case .untilQuit: SettingsL10n.string("Until Shaar quits")
      case .always: SettingsL10n.string("Always")
      }
    }
  }
#endif
