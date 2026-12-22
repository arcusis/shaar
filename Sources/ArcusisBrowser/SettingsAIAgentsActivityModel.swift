// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Observation
  import ShaarAgentProtocol

  /// The log of what agents did, as Settings shows it.
  @MainActor @Observable
  final class SettingsAIAgentsActivityModel {
    /// The log can hold far more than anybody reads on this page.
    nonisolated static let maxRecords = 2_000
    static let pageSize = 50

    enum Failure: Equatable {
      case reading, clearing
      /// Trying again cannot help while this folder is there.
      case folderInTheWay(String)
    }

    /// The newest first.
    private(set) var records: [AgentActivityRecord] = []
    private(set) var failure: Failure?
    private(set) var shownCount = pageSize
    var isAskingToClear = false
    var search = "" { didSet { shownCount = Self.pageSize } }
    var profileID: UUID? { didSet { shownCount = Self.pageSize } }

    private let log: AgentActivityLog

    init(log: AgentActivityLog) {
      self.log = log
    }

    var matching: [AgentActivityRecord] {
      records.filter { record in
        (profileID == nil || record.profileID == profileID) && matchesSearch(record)
      }
    }

    private func matchesSearch(_ record: AgentActivityRecord) -> Bool {
      let words = search.trimmingCharacters(in: .whitespaces)
      let texts = [record.settingsName, record.settingsAction, record.settingsSite ?? ""]
      return words.isEmpty || texts.contains { $0.localizedStandardContains(words) }
    }

    func showMore() {
      shownCount += Self.pageSize
    }

    func reload() async {
      do {
        records = try await inBackground { log in
          try log.records(limit: Self.maxRecords).reversed()
        }
        failure = nil
      } catch {
        // Old entries would look like all there is.
        records = []
        failure = failure(.reading)
      }
    }

    func clear() async {
      do {
        try await inBackground { try $0.clear() }
        await reload()
      } catch {
        await reload()
        failure = failure(.clearing)
      }
    }

    /// The log says which sites an agent visited, so it is part of the history of a profile.
    func remove(profileID: UUID) async throws {
      do {
        try await inBackground { try $0.remove(profileID: profileID) }
        await reload()
      } catch {
        failure = failure(.clearing)
        throw error
      }
    }

    private func failure(_ failure: Failure) -> Failure {
      log.folderInTheWay.map { .folderInTheWay($0.path) } ?? failure
    }

    private func inBackground<Result: Sendable>(
      _ body: @escaping @Sendable (AgentActivityLog) throws -> Result
    ) async throws -> Result {
      let log = log
      return try await Task.detached(priority: .userInitiated) { try body(log) }.value
    }
  }

  extension AgentPeerKey {
    /// What the log keeps of an agent. Settings recognizes our own tool by it.
    var activityID: String {
      switch self {
      case .pairedGrant(let id): "program:\(id.uuidString.lowercased())"
      case .verifiedCode(let teamID, let signingID, _): "app:\(teamID):\(signingID)"
      }
    }

    fileprivate static let ourToolActivityIDs = Set(
      sharedCLIBucketIDs.map { AgentPeerKey.pairedGrant(grantID: $0).activityID })
  }

  extension AgentActivityRecord {
    /// The action of an entry that says that the user stopped the agent. It is no method.
    static let stopAction = "session.stop"

    var isOfOurTool: Bool { AgentPeerKey.ourToolActivityIDs.contains(agentID) }

    var settingsName: String {
      AgentPeerKey.settingsName(saved: agentDisplayName, isOurTool: isOfOurTool)
    }

    var settingsBadge: String {
      AgentPeerKey.settingsBadge(isOurTool: isOfOurTool, trust: trustTier)
    }

    /// Any program of the user can write to the log, so this is cleaned like a name.
    var settingsSite: String? { originHost.map { AgentStringSanitizer.sanitizeLabel($0) } }

    var settingsAction: String {
      guard action != Self.stopAction else { return SettingsL10n.string("Stopped by you") }
      // Nothing that a program could have written stands before the label.
      return AgentMethod(rawValue: action)?.settingsTitle ?? SettingsL10n.string("Unknown action")
    }
  }

  extension AgentMethod {
    /// What the agent wanted to do. Whether it happened is said by the outcome.
    var settingsTitle: String {
      switch self {
      case .status: SettingsL10n.string("Ask whether Shaar runs")
      case .profiles: SettingsL10n.string("List profiles")
      case .tabs: SettingsL10n.string("List tabs")
      case .windowsList: SettingsL10n.string("List windows")
      case .windowsCreate: SettingsL10n.string("Open a window")
      case .windowsFocus: SettingsL10n.string("Bring a window to the front")
      case .windowsClose: SettingsL10n.string("Close a window")
      case .open: SettingsL10n.string("Open a page")
      case .snapshot: SettingsL10n.string("Read a page")
      case .click: SettingsL10n.string("Click")
      case .fill: SettingsL10n.string("Fill in a field")
      case .press: SettingsL10n.string("Press a key")
      case .scroll: SettingsL10n.string("Scroll")
      case .wait: SettingsL10n.string("Wait for a page")
      case .upload: SettingsL10n.string("Upload a file")
      case .screenshot: SettingsL10n.string("Take a picture of a page")
      case .downloadsList: SettingsL10n.string("List downloads")
      case .downloadGet: SettingsL10n.string("Look at a download")
      case .downloadWait: SettingsL10n.string("Wait for a download")
      case .closeTab: SettingsL10n.string("Close a tab")
      }
    }
  }

  extension AgentActivityOutcome {
    var settingsTitle: String {
      switch self {
      case .allowed: SettingsL10n.string("Allowed")
      case .denied: SettingsL10n.string("Denied")
      case .blocked: SettingsL10n.string("Blocked")
      case .error: SettingsL10n.string("Did not work")
      case .stopped: SettingsL10n.string("Stopped")
      case .paused: SettingsL10n.string("Paused")
      case .revoked: SettingsL10n.string("Access removed")
      }
    }

    var settingsSymbol: String {
      switch self {
      case .allowed: "checkmark.circle"
      case .denied, .stopped: "hand.raised"
      case .blocked, .revoked: "nosign"
      case .error: "exclamationmark.triangle"
      case .paused: "pause.circle"
      }
    }
  }
#endif
