// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import ShaarAgentProtocol
  import SwiftUI
  import XCTest

  @testable import ArcusisBrowser

  /// Pictures of Settings → AI Agents. The windows are never put on a screen.
  /// `SHAAR_AI_AGENTS_CAPTURE` names the folder. For Hebrew, `BrowserLanguage.selection` is `he`.
  @MainActor final class SettingsAIAgentsVisualTests: XCTestCase {
    private let home = BrowserSettingsProfile(id: UUID(), name: "Home", spaces: [])
    private let work = BrowserSettingsProfile(
      id: UUID(), name: "Work", color: ProfileColorChoice(tint: .lavender), symbol: "briefcase",
      spaces: [])
    private let vault = AgentTestVault()

    private var folder: URL {
      get throws {
        guard let path = ProcessInfo.processInfo.environment["SHAAR_AI_AGENTS_CAPTURE"] else {
          throw XCTSkip("Pictures need SHAAR_AI_AGENTS_CAPTURE")
        }
        let folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
      }
    }

    func testPageWithAgents() throws {
      try capture(try usedModel(), "agents", height: 900)
    }

    func testPageThatNobodyUsedYet() throws {
      let store = AgentControlStore(vault: vault, channel: .stable)
      try capture(SettingsAIAgentsModel(store: store), "unused", height: 420)
    }

    func testDamagedEntry() throws {
      vault.data = Data("no entry".utf8)
      let store = AgentControlStore(vault: vault, channel: .stable)
      try capture(SettingsAIAgentsModel(store: store), "damaged", height: 260)
    }

    func testEntryOfANewerShaar() throws {
      vault.data = Data(#"{"version": 99}"#.utf8)
      let store = AgentControlStore(vault: vault, channel: .stable)
      try capture(SettingsAIAgentsModel(store: store), "newer", height: 200)
    }

    func testActivity() async throws {
      let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: folder) }
      let log = AgentActivityLog(folder: folder)
      let ourTool = AgentPeerKey.pairedGrant(grantID: AgentPeerVerifier.sharedCLIBucketID)
      let editor = AgentPeerKey.pairedGrant(grantID: UUID())
      let imitation = "shaar command · Part of Shaar · bank.example · Home · · · · · · · · · · ·"
      for (index, (key, action, site, outcome)) in [
        (ourTool, "open", "example.com", AgentActivityOutcome.allowed),
        (ourTool, "fill", "example.com", .denied), (editor, "snapshot", "example.org", .allowed),
        (editor, "click", "shop.example.org", .blocked),
        (editor, AgentActivityRecord.stopAction, nil as String?, .stopped),
      ].enumerated() {
        try log.append(
          AgentActivityRecord(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 60),
            agentID: key.activityID, agentDisplayName: index == 2 ? imitation : "Notes",
            trustTier: index == 2 ? .adHocOrUnsigned : .verifiedTeamApp,
            profileID: index < 2 ? home.id : work.id, action: action, originHost: site,
            outcome: outcome))
      }
      let activity = SettingsAIAgentsActivityModel(log: log)
      await activity.reload()
      XCTAssertEqual(activity.records.count, 5)
      let store = AgentControlStore(vault: vault, channel: .stable)
      try capture(
        SettingsAIAgentsModel(store: store), activity: activity, "activity", height: 900)
    }

    func testCommand() throws {
      let root = URL(fileURLWithPath: "/private/tmp/shaar-command-pictures")
      let personal = root.appending(path: ".local/bin")
      let app = root.appending(path: "Shaar.app")
      let programs = app.appending(path: "Contents/MacOS")
      defer { try? FileManager.default.removeItem(at: root) }
      try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
      let tool = programs.appending(path: "shaar")
      XCTAssertTrue(
        FileManager.default.createFile(
          atPath: tool.path, contents: Data(), attributes: [.posixPermissions: 0o755]))
      let installer = ShaarCommandInstaller(app: app, folders: [personal], isInPassingPlace: false)
      let installed = SettingsShaarCommandModel(installer: installer) { _ in }
      installed.install()
      let store = AgentControlStore(vault: vault, channel: .stable)
      try capture(
        SettingsAIAgentsModel(store: store), command: installed, "command", height: 700)
      let missing = ShaarCommandInstaller(
        app: root.appending(path: "Other.app"), folders: [], isInPassingPlace: false)
      try capture(
        SettingsAIAgentsModel(store: store), command: SettingsShaarCommandModel(installer: missing),
        "command-missing", height: 600)
    }

    private func usedModel() throws -> SettingsAIAgentsModel {
      let store = AgentControlStore(vault: vault, channel: .stable)
      let ourTool = AgentPeerKey.pairedGrant(grantID: AgentPeerVerifier.sharedCLIBucketID)
      let editor = AgentPeerKey.pairedGrant(grantID: UUID())
      let stopped = AgentPeerKey.pairedGrant(grantID: UUID())
      try store.turnOn(in: home.id)
      for (key, name, lifetime) in [
        (ourTool, "Shaar CLI", AgentApprovalLifetime.always), (editor, "Notes", .untilQuit),
        (stopped, "Helper", .untilQuit),
      ] {
        try store.allow(
          AgentApproval(
            peerKey: key, profileID: home.id, level: .ask, lifetime: lifetime, displayName: name,
            trustTier: key == editor ? .verifiedTeamApp : .adHocOrUnsigned))
      }
      try store.stop(
        AgentUserStop(
          peerKey: stopped, profileID: home.id, displayName: "Helper", trustTier: .adHocOrUnsigned))
      try store.stop(
        AgentUserStop(
          peerKey: ourTool, profileID: work.id, displayName: "Shaar CLI", trustTier: .cliWrapper))
      return SettingsAIAgentsModel(store: store)
    }

    private func capture(
      _ model: SettingsAIAgentsModel, command: SettingsShaarCommandModel? = nil,
      activity: SettingsAIAgentsActivityModel? = nil,
      _ name: String, height: CGFloat
    ) throws {
      _ = NSApplication.shared
      let profiles = [home, work]
      model.reload(profileIDs: profiles.map(\.id))
      let language = BrowserLanguage.currentLaunchLanguage.localeIdentifier
      for (suffix, scheme, appearance) in [
        ("light", ColorScheme.light, NSAppearance.Name.aqua), ("dark", .dark, .darkAqua),
      ] {
        let pane = SettingsAIAgentsPane(
          profiles: profiles, model: model, command: command, activity: activity
        )
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, scheme)
        .settingsLocalization()
        let url = try folder.appending(path: "\(name)-\(language)-\(suffix).png")
        let image = try VisualCapture.renderOffscreen(
          pane, size: NSSize(width: 560, height: height), appearance: appearance, to: url)
        XCTAssertEqual(image.pixelsHigh, Int(height))
      }
    }
  }
#endif
