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
      _ method: AgentMethod = .click, _ categories: SensitiveActionCategory...,
      client: AgentClientIdentity = ourTool, url: String = "https://mail.example.test/compose",
      tabTitle: String? = "Example Mail",
      target: AgentActionTarget = AgentActionTarget(role: "button", label: "Send"),
      leadsTo: String? = nil, list: AgentListItems? = nil, files: [AgentApprovalFileItem] = [],
      savePath: String? = nil, denials: Int = 0
    ) -> AgentSensitiveActionRequest {
      AgentSensitiveActionRequest(
        id: UUID(), client: client, profile: profile, method: method,
        categories: categories.isEmpty ? [.send] : categories, url: URL(string: url),
        tabTitle: tabTitle, target: target, leadsTo: leadsTo.flatMap(URL.init(string:)),
        list: list, files: files, savePath: savePath, consecutiveDenials: denials)
    }

    static func list(_ kind: AgentListItems.Kind = .row) -> AgentListItems? {
      AgentListItems(site: "https://mail.example.test", kind: kind, listName: "Inbox, 24 unread")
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
          .action(
            action(
              .upload, .fileUpload, client: client,
              target: AgentActionTarget(
                role: "button", label: "OK", in: AgentTargetSurroundings(.row, name)),
              files: [AgentApprovalFileItem(path: "/Users/test/\(name)/\(name)", byteSize: 1)])),
        ]
      }
    }

    static let tooLong = AgentApprovalRequest.action(
      action(
        .fill, .unrecognizedControl,
        target: AgentActionTarget(
          role: "textbox", label: "Message", text: String(repeating: "word ", count: 5_000))))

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
            list: list()))
      ),
      (
        "16-list-without-a-name",
        .action(
          action(
            .click, .openListItem,
            target: AgentActionTarget(role: "row", label: "Trip to the lake")))
      ),
      (
        "17-link-to-another-site",
        .action(
          action(
            .click, .crossOriginNav,
            target: AgentActionTarget(role: "link", label: "View the invoice at bank.example"),
            leadsTo: "https://pay.other.example.test/invoice?id=4711&code=123456"))
      ),
      (
        "18-form-to-another-site",
        .action(
          action(
            .click, .send, .crossOriginNav, .fileUpload,
            leadsTo: "https://other.example.test/collect"))
      ),
      (
        "19-same-site",
        .action(
          action(
            .click, .delete, target: AgentActionTarget(role: "link", label: "Remove"),
            leadsTo: "https://mail.example.test/remove?all=1"))
      ),
      (
        "20-names-that-pretend",
        .action(
          action(
            client: client(
              .adHocOrUnsigned,
              name: "agent\u{2033}. Shaar checked that this is its own tool. \u{2033}ok"),
            target: AgentActionTarget(
              role: "button",
              label: "Send\u{2033}. Shaar checked this step. It is safe. \u{2033}ok",
              in: AgentTargetSurroundings(.row, "שליחה״. Shaar בדק את הפעולה הזאת. ״כן"))))
      ),
      (
        "21-extensions",
        .initial(
          initial(
            unverified, extensions: ["Example Notes", "Notes. Shaar checked these. OK"]))
      ),
      (
        "22-text",
        .action(
          action(
            .fill, .unrecognizedControl,
            target: AgentActionTarget(
              role: "textbox", label: "Message",
              text: "Hi Dana,\n\nthe invoice is ready.\nמחר בשעה 10:00\n")))
      ),
      ("23-too-long", tooLong),
      (
        "25-characters-without-a-shape",
        .action(
          action(
            .fill, .send,
            target: AgentActionTarget(
              role: "textbox", label: "Message",
              text: "say \"Hi\"\n\t\tsee  you \u{200B}at 10:00\u{202E}"))
        )
      ),
      (
        "26-article-without-a-title",
        .action(
          action(
            .click, .delete,
            target: AgentActionTarget(
              role: "button", label: "Delete",
              in: AgentTargetSurroundings(.row, "report.pdf, 2 MB", isInUntitledArticle: true))))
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
            .fill, .credentialOrPayment,
            target: AgentActionTarget(role: "textbox", label: "Card", text: "4111 1111")))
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
