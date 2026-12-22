// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  @testable import ArcusisBrowser

  /// Made-up questions for the tests of the approval window.
  enum AgentApprovalSamples {
    static let ourTool = client(
      .cliWrapper, key: .pairedGrant(grantID: AgentPeerKey.stableSharedCLIBucketID),
      name: "Shaar CLI", launcher: "agent-tool")
    static let signedApp = client(
      .verifiedTeamApp, name: "Example Helper", team: "EXAMPLE123",
      signingID: "com.example.helper")
    static let unverified = client(.adHocOrUnsigned, name: "agent-tool")

    static func client(
      _ tier: AgentTrustTier, key: AgentPeerKey = .pairedGrant(grantID: UUID()),
      name: String, team: String? = nil, signingID: String? = nil, launcher: String? = nil,
      hint: String? = nil
    ) -> AgentClientIdentity {
      AgentClientIdentity(
        peer: VerifiedAgentPeer(
          peerKey: key, trustTier: tier, displayName: name, signingID: signingID, teamID: team,
          executablePath: "/Applications/Example/agent-tool", pid: 1, pidVersion: 1,
          reportedHint: hint, launcherDisplayName: launcher))
    }

    static let profile = AgentApprovalProfileSummary(
      BrowserProfile(name: "Work", tint: .ocean, symbol: "briefcase.fill"))

    static func initial(
      _ client: AgentClientIdentity = ourTool, extensions: [String] = [], denials: Int = 0,
      canKeepPermissions: Bool = true
    ) -> AgentInitialApprovalRequest {
      AgentInitialApprovalRequest(
        id: UUID(), client: client, profile: profile, globalExtensions: extensions,
        consecutiveDenials: denials, canKeepPermissions: canKeepPermissions)
    }

    static func action(
      _ method: AgentMethod = .click, _ category: SensitiveActionCategory = .send,
      client: AgentClientIdentity = ourTool, url: String = "https://mail.example.test/compose",
      tabTitle: String? = "Example Mail",
      target: AgentActionTarget = AgentActionTarget(role: "button", label: "Send"),
      kind: AgentListItems.Kind? = nil, files: [AgentApprovalFileItem] = [],
      savePath: String? = nil, denials: Int = 0
    ) -> AgentSensitiveActionRequest {
      AgentSensitiveActionRequest(
        id: UUID(), client: client, profile: profile, method: method, category: category,
        url: URL(string: url), tabTitle: tabTitle, target: target, listItemKind: kind,
        files: files, savePath: savePath, consecutiveDenials: denials)
    }
  }
#endif
