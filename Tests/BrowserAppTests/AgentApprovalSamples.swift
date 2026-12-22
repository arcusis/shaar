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

    static let manyFiles = AgentApprovalRequest.action(
      action(
        .upload, .fileUpload,
        files: (1...50).map {
          AgentApprovalFileItem(path: "/Users/test/Documents/report \($0).pdf", byteSize: 42_500)
        }))

    /// Questions with this name at every place where a foreign name can stand.
    static func named(_ name: String) -> [AgentApprovalRequest] {
      let ourTool = client(
        .cliWrapper, key: .pairedGrant(grantID: AgentPeerKey.stableSharedCLIBucketID),
        name: "Shaar CLI", launcher: name)
      let others = [
        client(.verifiedTeamApp, name: name, team: "EXAMPLE123"),
        client(.adHocOrUnsigned, name: name),
      ]
      let target = AgentActionTarget(role: "button", label: name)
      return ([ourTool] + others).flatMap { client -> [AgentApprovalRequest] in
        [
          .initial(initial(client, extensions: [name])),
          .action(action(client: client, tabTitle: name, target: target)),
        ]
      }
    }

    static let pictures: [(String, AgentApprovalRequest)] = [
      ("1-our-tool", .initial(initial())),
      ("2-signed-app", .initial(initial(signedApp, extensions: ["Example Notes"]))),
      ("3-unverified", .initial(initial(unverified, denials: 2))),
      ("4-send", .action(action())),
      (
        "5-nameless",
        .action(
          action(
            .click, .unlabeledControl, client: unverified,
            target: AgentActionTarget(role: "button")))
      ),
      (
        "6-key",
        .action(action(.press, .pageShortcut, target: AgentActionTarget(key: "Shift+3")))
      ),
      (
        "7-list",
        .action(
          action(
            .click, .openListItem,
            target: AgentActionTarget(role: "row", label: "Trip to the lake"),
            kind: .row))
      ),
      (
        "8-files",
        .action(
          action(
            .upload, .fileUpload, client: signedApp,
            target: AgentActionTarget(role: "button", label: "Choose files"),
            files: [
              AgentApprovalFileItem(path: "/Users/test/Documents/report.pdf", byteSize: 42_500),
              AgentApprovalFileItem(path: "/Users/test/Pictures/lake.heic", byteSize: 2_300_000),
            ], denials: 1))
      ),
      (
        "9-address",
        .action(
          action(
            .open, .crossOriginNav, url: "https://other.example.test/a?code=123456",
            tabTitle: nil, target: AgentActionTarget()))
      ),
      (
        "10-password",
        .action(
          action(
            .fill, .credentialOrPayment, target: AgentActionTarget(role: "textbox", label: "Card")))
      ),
      ("13-many-files", manyFiles),
      (
        "14-row",
        .action(
          action(
            .click, .delete,
            target: AgentActionTarget(
              role: "button", label: "Delete",
              in: AgentTargetSurroundings(.row, "Dana Levi: Invoice for March, 12:40"))))
      ),
      (
        "15-dialog",
        .action(
          action(
            .click, .unlabeledControl, client: unverified,
            target: AgentActionTarget(
              role: "button", in: AgentTargetSurroundings(.dialog, "לעזוב את Example?"))))
      ),
    ]
  }
#endif
