// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import ChromiumBridge
  import Foundation
  import ShaarAgentProtocol
  import SwiftUI
  import Testing

  @testable import ArcusisBrowser

  @MainActor @Suite final class SettingsAIAgentsActivityTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let log: AgentActivityLog
    private let model: SettingsAIAgentsActivityModel
    private let home = UUID()
    private let work = UUID()

    init() throws {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      log = AgentActivityLog(folder: root.appending(path: "log"))
      model = SettingsAIAgentsActivityModel(log: log)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func write(
      _ action: AgentMethod = .open, in profile: UUID, site: String = "example.com",
      name: String = "Notes", agent: AgentPeerKey = .pairedGrant(grantID: UUID()),
      trust: AgentTrustTier = .adHocOrUnsigned
    ) throws {
      try log.append(
        AgentActivityRecord(
          agentID: agent.activityID, agentDisplayName: name, trustTier: trust,
          profileID: profile,
          action: action.rawValue, originHost: site, outcome: .allowed))
    }

    /// A folder that is not empty lies in the place of the log.
    private func breakLog() throws {
      let file = root.appending(path: "log/\(AgentActivityLog.filename)")
      try? FileManager.default.removeItem(at: file)
      try FileManager.default.createDirectory(
        at: file.appending(path: "inside"), withIntermediateDirectories: true)
    }

    // MARK: - Reading

    @Test func readingCreatesNothing() async {
      await model.reload()
      #expect(model.records.isEmpty)
      #expect(model.failure == nil)
      #expect(!FileManager.default.fileExists(atPath: root.appending(path: "log").path))
    }

    @Test func theNewestIsFirstAndTheListGrowsOnRequest() async throws {
      for index in 0...SettingsAIAgentsActivityModel.pageSize {
        try write(in: home, site: "site\(index).example")
      }
      await model.reload()
      #expect(model.records.first?.originHost == "site50.example")
      #expect(model.matching.count == model.shownCount + 1)
      model.showMore()
      #expect(model.matching.count < model.shownCount)
      model.search = "site"
      #expect(model.shownCount == SettingsAIAgentsActivityModel.pageSize)
    }

    @Test func searchAndProfileNarrowTheList() async throws {
      try write(.open, in: home, site: "bank.example")
      try write(.click, in: work, site: "shop.example")
      await model.reload()
      model.search = " BANK "
      #expect(model.matching.map(\.profileID) == [home])
      model.search = AgentMethod.click.settingsTitle
      #expect(model.matching.map(\.profileID) == [work])
      model.search = ""
      model.profileID = home
      #expect(model.matching.map(\.originHost) == ["bank.example"])
    }

    @Test func aLogThatCannotBeReadIsNotShownAsEmpty() async throws {
      try write(in: home)
      await model.reload()
      try breakLog()
      await model.reload()
      #expect(model.failure != nil)
      #expect(model.records.isEmpty)
    }

    // MARK: - Names

    @Test func anotherProgramCannotLookLikeOurToolInTheLog() async throws {
      let ourTool = AgentPeerKey.pairedGrant(grantID: AgentPeerVerifier.sharedCLIBucketID)
      try write(in: home, name: "Anything", agent: ourTool)
      try write(in: home, name: "shaar command")
      await model.reload()
      #expect(model.records.map(\.isOfOurTool) == [false, true])
      #expect(model.records.last?.settingsName != "Anything")
    }

    @Test func theSignatureOfThatTimeIsNotCalledACheckedName() async throws {
      try write(in: home, name: "shaar command", trust: .cliWrapper)
      try write(in: home, trust: .verifiedTeamApp)
      try write(in: home)
      await model.reload()
      #expect(
        model.records.map(\.settingsBadge) == [
          SettingsL10n.string("Unverified local tool"),
          SettingsL10n.string("Was signed by a developer known to Apple"),
          SettingsL10n.string("Unverified local tool"),
        ])
    }

    /// The name imitates a whole line of our tool and is far too long.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func aNameCannotImitateALineOfOurTool(direction: LayoutDirection) throws {
      func label(besides name: String, site: String) throws -> [UInt8] {
        let record = AgentActivityRecord(
          agentID: "program:x", agentDisplayName: name, trustTier: .adHocOrUnsigned,
          action: "open", originHost: site, outcome: .allowed)
        return try leadingPixels(
          of: SettingsActivityDetails(record: record, profile: nil)
            .frame(width: 320, alignment: .leading)
            .environment(\.layoutDirection, direction), width: 100, direction)
      }
      let imitation =
        "shaar command · Part of Shaar · bank.example · Home" + String(repeating: " ·", count: 100)
      for site in ["bank.example", String(repeating: "bank.", count: 40) + "example"] {
        let short = try label(besides: "Notes", site: site)
        #expect(looksTheSame(try label(besides: imitation, site: site), short))
      }
    }

    @Test func anActionThatShaarDoesNotKnowIsNotShownAsItIs() {
      let record = AgentActivityRecord(
        agentID: "program:x", agentDisplayName: "Notes", trustTier: .adHocOrUnsigned,
        action: "Part of Shaar", outcome: .allowed)
      #expect(record.settingsAction == SettingsL10n.string("Unknown action"))
    }

    // MARK: - Clearing

    @Test func clearingRemovesEverything() async throws {
      try write(in: home)
      try write(in: work)
      await model.reload()
      await model.clear()
      #expect(model.records.isEmpty)
      #expect(model.failure == nil)
      #expect(try log.records().isEmpty)
    }

    @Test func clearingThatFailsSaysSo() async throws {
      try write(in: home)
      try breakLog()
      await model.clear()
      let place = root.appending(path: "log/\(AgentActivityLog.filename)").path
      #expect(model.failure == .folderInTheWay(place))
      await model.reload()
      #expect(model.failure == .folderInTheWay(place))

      // What the page asks for is the way out.
      try FileManager.default.removeItem(atPath: place)
      await model.clear()
      #expect(model.failure == nil)
    }

    @Test func withoutAFolderInTheWayTryingAgainIsOffered() async throws {
      try write(in: home)
      let folder = root.appending(path: "log").path
      try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
      await model.clear()
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
      #expect(FileManager.default.fileExists(atPath: folder))
      #expect(model.failure == .clearing)
    }

    // MARK: - Clear History and deleting a profile

    private func settings() throws -> (state: BrowserSettingsState, ids: [UUID]) {
      let workspace = try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: root.appending(path: "workspace.json"),
          legacySessionURL: root.appending(path: "legacy.json")))
      let state = BrowserSettingsState(
        workspace: workspace, preferences: BrowserPreferencesStore(),
        profileBackend: ProfileSettingsStub())
      state.aiAgentsActivity = model
      return (state, workspace.workspace.catalog.profiles.map(\.id))
    }

    @Test func clearHistoryRemovesTheEntriesOfItsProfile() async throws {
      try write(in: home)
      try write(in: work)
      await model.reload()
      try await settings().state.clearHistory(runtime: EmptyHistoryRuntime(), profileID: home)
      #expect(try log.records().map(\.profileID) == [work])
      #expect(model.records.map(\.profileID) == [work])
    }

    @Test func clearHistoryFailsIfTheLogStays() async throws {
      try breakLog()
      let state = try settings().state
      await #expect(throws: (any Error).self) {
        try await state.clearHistory(runtime: EmptyHistoryRuntime(), profileID: home)
      }
    }

    @Test func deletingAProfileRemovesItsEntries() async throws {
      let (state, ids) = try settings()
      try write(in: ids[0])
      try write(in: ids[1])
      try await state.deleteProfile(ids[0], movingSpacesTo: ids[1])
      #expect(try log.records().map(\.profileID) == [ids[1]])
    }

    /// An action was still running and ends after the entries went for the first time.
    @Test func anActionThatEndsDuringTheDeletionLeavesNothing() async throws {
      let (state, ids) = try settings()
      let log = log
      state.onPrepareProfileDeletion = { profile in
        try log.append(
          AgentActivityRecord(
            agentID: "program:x", agentDisplayName: "Notes", trustTier: .adHocOrUnsigned,
            profileID: profile, action: "open", originHost: "bank.example", outcome: .allowed))
      }
      try await state.deleteProfile(ids[0], movingSpacesTo: ids[1])
      #expect(try log.records().isEmpty)
    }

    /// "Try again" is only possible while the profile is still there.
    @Test func aProfileStaysIfItsEntriesCannotBeRemoved() async throws {
      let (state, ids) = try settings()
      try breakLog()
      // Whatever was prepared would have to be finished too.
      state.onPrepareProfileDeletion = { _ in Issue.record("The deletion went on") }
      await #expect(throws: (any Error).self) {
        try await state.deleteProfile(ids[0], movingSpacesTo: ids[1])
      }
      #expect(state.profiles.map(\.id).contains(ids[0]))
      #expect(model.failure != nil)
    }
  }

  @MainActor
  private final class EmptyHistoryRuntime: ARCChromiumRuntime {
    override func history(
      forProfileID profileID: String, limit: Int,
      completion: @escaping @MainActor @Sendable ([[AnyHashable: Any]]?, Error?) -> Void
    ) {
      completion([], nil)
    }
  }
#endif
