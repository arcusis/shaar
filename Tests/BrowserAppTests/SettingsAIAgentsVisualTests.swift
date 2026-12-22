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

  /// What a user sees and can press in Settings → AI Agents. The windows are never put on a screen.
  /// `SHAAR_AI_AGENTS_CAPTURE` names a folder for pictures. For Hebrew, `BrowserLanguage.selection`
  /// is `he`.
  @MainActor final class SettingsAIAgentsVisualTests: XCTestCase {
    private let home = BrowserSettingsProfile(id: UUID(), name: "Home", spaces: [])
    private let work = BrowserSettingsProfile(
      id: UUID(), name: "Work", color: ProfileColorChoice(tint: .lavender), symbol: "briefcase",
      spaces: [])
    private let vault = AgentTestVault()
    private let root = URL(
      fileURLWithPath: "/private/tmp/shaar-page-\(UUID().uuidString.prefix(8))")
    private let ourTool = AgentPeerKey.pairedGrant(grantID: AgentPeerVerifier.sharedCLIBucketID)
    private let editor = AgentPeerKey.pairedGrant(grantID: UUID())
    private lazy var store = AgentControlStore(vault: vault, channel: .stable)

    override func setUp() async throws {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
      try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Profiles and permissions

    func testPageWithAgents() throws {
      let model = try usedModel()
      let ask = AgentPermissionLevel.ask.settingsTitle
      let warning = "An extension in this profile"
      let page = try open(model, "agents", height: 1000, warnings: [work.id: [warning]])
      defer { page.close() }
      XCTAssertEqual(profileSwitch(home, in: page)?.isOn, true)
      XCTAssertEqual(profileSwitch(work, in: page)?.isOn, false)
      assertShows(
        ["Home", "Work", warning, "Notes", "Helper", string("shaar command")], in: page)
      assertShows(
        [
          string("Agents with access"), string("Agents you stopped"), string("Part of Shaar"),
          string("Was signed by a developer known to Apple"), string("Unverified local tool"),
          string("Until Shaar quits"),
          string(
            "This stays after Shaar quits. Every program on this Mac that uses the shaar command has this access."
          ),
          string("If you allow it again, it has to ask you first."),
          format("If you allow it again, it gets its access back: %@.", ask),
          string(
            "Shaar recognizes this app by its place and its code. If both change at once, it can ask you again."
          ),
        ], in: page)
      let menus = page.elements.filter { $0.role == .popUpButton }
      XCTAssertEqual(
        menus.map { "\($0.text): \($0.value ?? "")" }.sorted(),
        [
          format("Access of %@", "Notes") + ": \(ask)",
          format("Access of %@", string("shaar command")) + ": \(ask)",
          format("How long %@ has access", string("shaar command")) + ": \(string("Always"))",
        ].sorted())
    }

    func testTheButtonsOfAnAgentReachThatAgent() throws {
      let model = try usedModel()
      let page = try open(model, height: 1000)
      defer { page.close() }
      try press(format("Remove access of %@", "Notes"), in: page)
      XCTAssertEqual(model.permissions.map(\.peerKey), [ourTool])
      XCTAssertFalse(page.has("Notes"))
      try press(format("Allow %@ again", "Helper"), in: page)
      XCTAssertEqual(model.stoppedAgents.map(\.stop.peerKey), [ourTool])
      XCTAssertTrue(page.has("Helper"), "It gets its access back")
      try press(string("Remove All Access"), in: page)
      XCTAssertTrue(model.permissions.isEmpty)
      assertShows([string("No agent has access now.")], in: page)
      XCTAssertNil(page.button(string("Remove All Access")))
    }

    func testPageThatNobodyUsedYet() throws {
      let model = SettingsAIAgentsModel(store: store)
      let page = try open(model, "unused", height: 420)
      defer { page.close() }
      assertShows(
        [string("No agent has access now."), SettingsAIAgentsPane.profilesFooter], in: page)
      XCTAssertNil(page.button(string("Remove All Access")))
      XCTAssertFalse(page.has(string("Agents you stopped")))
      XCTAssertEqual(profileSwitch(home, in: page)?.isOn, false)
      page.press(try XCTUnwrap(profileSwitch(work, in: page)))
      XCTAssertEqual(model.profilesTurnedOn, [work.id])
      XCTAssertEqual(profileSwitch(work, in: page)?.isOn, true)
      XCTAssertEqual(profileSwitch(home, in: page)?.isOn, false)
    }

    // MARK: - What went wrong

    func testDamagedEntry() throws {
      vault.data = Data("no entry".utf8)
      let page = try open(SettingsAIAgentsModel(store: store), "damaged", height: 260)
      defer { page.close() }
      assertOnlyTheProblem(.damaged, in: page)
      XCTAssertEqual(page.button(string("Start Again…"))?.isEnabled, true)
      XCTAssertNil(page.button(string("Try Again")))
    }

    func testEntryOfANewerShaar() throws {
      vault.data = Data(#"{"version": 99}"#.utf8)
      let page = try open(SettingsAIAgentsModel(store: store), "newer", height: 200)
      defer { page.close() }
      assertOnlyTheProblem(.newer, in: page)
      XCTAssertNil(page.button(string("Start Again…")), "It would be replaced")
      XCTAssertNil(page.button(string("Try Again")))
    }

    func testALockedKeychainEndsWithTryAgain() throws {
      vault.fail(reading: .locked)
      let page = try open(SettingsAIAgentsModel(store: store), "locked", height: 420)
      defer { page.close() }
      assertOnlyTheProblem(.locked, in: page)
      vault.fail()
      try press(string("Try Again"), in: page)
      XCTAssertFalse(page.has(AgentControlProblem.locked.text))
      XCTAssertNotNil(profileSwitch(home, in: page))
    }

    func testChangesThatCouldNotBeSaved() throws {
      let model = SettingsAIAgentsModel(store: store)
      let page = try open(model, height: 460)
      defer { page.close() }
      vault.fail(writing: .refused(code: 5))
      page.press(try XCTUnwrap(profileSwitch(home, in: page)))
      XCTAssertEqual(profileSwitch(home, in: page)?.isOn, false)
      assertShows([string("This could not be saved. Try again.")], in: page)
      vault.fail()
      page.press(try XCTUnwrap(profileSwitch(home, in: page)))
      vault.fail(writing: .refused(code: 5))
      page.press(try XCTUnwrap(profileSwitch(home, in: page)))
      XCTAssertEqual(profileSwitch(home, in: page)?.isOn, false)
      assertShows([try XCTUnwrap(model.unsavedChangesText)], in: page)
    }

    // MARK: - Activity

    func testActivity() async throws {
      let imitation = "shaar command · Part of Shaar · bank.example · Home · · · · · · · · · · ·"
      let entries: [Entry] = [
        Entry(agent: ourTool, action: "open", site: "example.com", outcome: .allowed),
        Entry(agent: ourTool, action: "fill", site: "example.com", outcome: .denied),
        Entry(
          agent: editor, name: imitation, trust: .adHocOrUnsigned, profile: work,
          action: "snapshot", site: "example.org", outcome: .allowed),
        Entry(
          agent: editor, profile: work, action: "click", site: "shop.example.org",
          outcome: .blocked),
        Entry(
          agent: editor, profile: work, action: AgentActivityRecord.stopAction, site: nil,
          outcome: .stopped),
      ]
      let activity = try await self.activity(entries)
      let page = try open(
        SettingsAIAgentsModel(store: store), activity: activity, "activity", height: 900)
      defer { page.close() }
      let rows = rows(of: activity, in: page)
      XCTAssertEqual(rows.count, 5)
      for (row, entry) in zip(rows, entries.reversed()) {
        let name = entry.agent == ourTool ? string("shaar command") : entry.name
        let parts = [
          entry.title, entry.outcome.settingsTitle, name, (entry.profile ?? home).name, entry.site,
        ]
        for part in parts.compactMap({ $0 }) {
          XCTAssertTrue(row.contains(part), "\(part) is missing in: \(row)")
        }
      }
      XCTAssertNotNil(page.element("settings.aiAgents.activity.search"))
      XCTAssertEqual(page.button(string("Clear Activity…"))?.isEnabled, true)
      XCTAssertNil(page.button(string("Show More")))
    }

    func testEveryActionAndOutcomeHasItsOwnName() async throws {
      let outcomes = AgentActivityOutcome.allCases
      let entries = AgentMethod.allCases.enumerated().map { index, method in
        Entry(
          agent: editor, action: method.rawValue, site: "example.com",
          outcome: outcomes[index % outcomes.count])
      }
      let activity = try await self.activity(entries)
      let page = try open(
        SettingsAIAgentsModel(store: store), activity: activity, height: 2600)
      defer { page.close() }
      let rows = rows(of: activity, in: page)
      XCTAssertEqual(rows.count, entries.count)
      for (row, entry) in zip(rows, entries.reversed()) {
        XCTAssertTrue(row.contains(entry.title) && row.contains(entry.outcome.settingsTitle), row)
      }
      XCTAssertFalse(rows.contains { $0.contains(string("Unknown action")) })
      XCTAssertEqual(Set(AgentMethod.allCases.map(\.settingsTitle)).count, entries.count)
      XCTAssertEqual(Set(outcomes.map(\.settingsTitle)).count, outcomes.count)
    }

    func testALongListGrowsOnRequest() async throws {
      let size = SettingsAIAgentsActivityModel.pageSize
      let entries = (0..<size + 2).map {
        Entry(agent: editor, action: "open", site: "site\($0).example", outcome: .allowed)
      }
      let activity = try await self.activity(entries)
      let page = try open(
        SettingsAIAgentsModel(store: store), activity: activity, height: 5400)
      defer { page.close() }
      XCTAssertEqual(rows(of: activity, in: page).count, size)
      try press(string("Show More"), in: page)
      XCTAssertEqual(rows(of: activity, in: page).count, size + 2)
      XCTAssertNil(page.button(string("Show More")))
      activity.search = "site7.example"
      page.settle()
      XCTAssertEqual(rows(of: activity, in: page).count, 1)
      activity.search = "nobody"
      page.settle()
      assertShows([string("No matching activity")], in: page)
      XCTAssertNotNil(
        page.element("settings.aiAgents.activity.search"), "It is the way back to the list")
    }

    func testActivityThatIsEmptyOrCannotBeRead() async throws {
      let activity = try await self.activity([])
      let page = try open(
        SettingsAIAgentsModel(store: store), activity: activity, height: 560)
      defer { page.close() }
      assertShows([string("No activity yet")], in: page)
      XCTAssertNil(page.button(string("Clear Activity…")))

      let inTheWay = root.appending(path: "log/\(AgentActivityLog.filename)")
      try FileManager.default.createDirectory(
        at: inTheWay.appending(path: "inside"), withIntermediateDirectories: true)
      await activity.reload()
      page.settle()
      XCTAssertFalse(page.has(string("No activity yet")), "An unreadable list is not empty")
      assertShows(
        [
          format(
            "A folder is in the place of the activity: %@. Move this folder away. Until then you cannot clear the activity or delete a profile.",
            inTheWay.path)
        ], in: page)
      XCTAssertNotNil(page.button(string("Clear Activity…")))
    }

    // MARK: - The command

    func testCommand() throws {
      var copied: [String] = []
      let installer = try installer()
      let command = SettingsShaarCommandModel(installer: installer) { copied.append($0) }
      let page = try open(
        SettingsAIAgentsModel(store: store), command: command, height: 740)
      defer { page.close() }
      assertShows([string("Not installed"), SettingsShaarCommandSection.footer], in: page)
      XCTAssertEqual(page.button(string("Remove Command"))?.isEnabled, false)
      try press(string("Install Command"), in: page)
      XCTAssertEqual(installer.state(), .installed(at: personal.appending(path: "shaar").path))
      assertShows(
        [
          string("Installed"), personal.appending(path: "shaar").path,
          ShaarCommandInstaller.searchPathLine,
        ], in: page)
      XCTAssertEqual(page.button(string("Install Command"))?.isEnabled, false)
      try save(page.host, as: "command")

      let copyButtons = page.elements.filter { $0.role == .button && $0.text == string("Copy") }
      XCTAssertEqual(copyButtons.count, 2)
      copyButtons.first.map(page.press)
      XCTAssertEqual(copied, [ShaarCommandInstaller.searchPathLine])
      try press(string("Copy"), in: page)
      XCTAssertEqual(copied.last, try installer.setupForAIApps())
      XCTAssertNotNil(page.button(string("Copied")))

      try press(string("Remove Command"), in: page)
      XCTAssertEqual(installer.state(), .notInstalled)
      assertShows([string("Not installed")], in: page)
    }

    func testACommandThatCannotBeInstalledSaysWhy() throws {
      let missing = ShaarCommandInstaller(
        app: root.appending(path: "Other.app"), folders: [personal], isInPassingPlace: false)
      let moving = ShaarCommandInstaller(
        app: root.appending(path: "Shaar.app"), folders: [personal], isInPassingPlace: true)
      let taken = try installer()
      try FileManager.default.createDirectory(at: personal, withIntermediateDirectories: true)
      try Data("other".utf8).write(to: personal.appending(path: "shaar"))
      for installer in [missing, moving, taken] {
        let command = SettingsShaarCommandModel(installer: installer) { _ in }
        let page = try open(
          SettingsAIAgentsModel(store: store), command: command, height: 700)
        defer { page.close() }
        let state = installer.state()
        assertShows([state.title, try XCTUnwrap(state.explanation)], in: page)
        XCTAssertEqual(page.button(string("Install Command"))?.isEnabled, false)
        XCTAssertEqual(page.button(string("Remove Command"))?.isEnabled, false)
        XCTAssertEqual(
          page.button(string("Copy"))?.isEnabled, installer.state() == taken.state(),
          "The setup needs a tool that stays where it is")
      }
    }

    func testAFolderThatCannotBeChanged() throws {
      let installer = try installer()
      let command = SettingsShaarCommandModel(installer: installer) { _ in }
      let page = try open(
        SettingsAIAgentsModel(store: store), command: command, height: 760)
      defer { page.close() }
      let parent = personal.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
      chmod(parent.path, 0o555)
      try press(string("Install Command"), in: page)
      chmod(parent.path, 0o755)
      assertShows([string("This did not work. Try again."), string("Not installed")], in: page)

      try press(string("Install Command"), in: page)
      XCTAssertFalse(page.has(string("This did not work. Try again.")))
      chmod(personal.path, 0o555)
      command.refresh()
      page.settle()
      assertShows([try XCTUnwrap(command.administratorText)], in: page)
      XCTAssertEqual(page.button(string("Remove Command"))?.isEnabled, false)
      chmod(personal.path, 0o755)
    }

    // MARK: - Opening the page

    private func open(
      _ model: SettingsAIAgentsModel, command: SettingsShaarCommandModel? = nil,
      activity: SettingsAIAgentsActivityModel? = nil, _ name: String? = nil, height: CGFloat,
      warnings: [UUID: [String]] = [:]
    ) throws -> UnseenPage {
      let profiles = [home, work]
      model.reload(profileIDs: profiles.map(\.id))
      func page(_ scheme: ColorScheme) -> UnseenPage {
        UnseenPage(
          SettingsAIAgentsPane(
            profiles: profiles, model: model, command: command, activity: activity,
            extensionWarnings: { warnings[$0] ?? [] }
          )
          .background(Color(nsColor: .windowBackgroundColor))
          .environment(\.colorScheme, scheme)
          .settingsLocalization(),
          size: NSSize(width: 560, height: height),
          appearance: scheme == .dark ? .darkAqua : .aqua)
      }
      if let name {
        let dark = page(.dark)
        defer { dark.close() }
        try assertReadable(dark)
        try save(dark.host, as: "\(name)-dark")
      }
      let light = page(.light)
      try assertReadable(light)
      if let name { try save(light.host, as: name) }
      return light
    }

    /// The name of a program may be cut off, so a row with one is not measured.
    private func assertReadable(_ page: UnseenPage) throws {
      let picture = try VisualCapture.bitmap(of: page.host)
      XCTAssertEqual(page.invisibleTexts(in: picture), [])
      XCTAssertEqual(page.cutOffTexts.filter { !$0.contains("example") }, [])
    }

    private func save(_ view: NSView, as name: String) throws {
      guard let path = ProcessInfo.processInfo.environment["SHAAR_AI_AGENTS_CAPTURE"] else {
        return
      }
      let folder = URL(fileURLWithPath: path)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let language = BrowserLanguage.currentLaunchLanguage.localeIdentifier
      _ = try VisualCapture.render(view, to: folder.appending(path: "\(name)-\(language).png"))
    }

    // MARK: - Reading and pressing

    private func assertShows(
      _ texts: [String], in page: UnseenPage, file: StaticString = #filePath, line: UInt = #line
    ) {
      let missing = texts.filter { !page.has($0) }
      XCTAssertEqual(missing, [], "The page has: \(page.texts)", file: file, line: line)
    }

    private func assertOnlyTheProblem(
      _ problem: AgentControlProblem, in page: UnseenPage, file: StaticString = #filePath,
      line: UInt = #line
    ) {
      assertShows([problem.text], in: page, file: file, line: line)
      XCTAssertNil(profileSwitch(home, in: page), file: file, line: line)
      XCTAssertFalse(page.has(string("Agents with access")), file: file, line: line)
    }

    private func press(
      _ button: String, in page: UnseenPage, file: StaticString = #filePath, line: UInt = #line
    ) throws {
      let found = try XCTUnwrap(page.button(button), "No button \(button)", file: file, line: line)
      XCTAssertTrue(found.isEnabled, "\(button) is off", file: file, line: line)
      page.press(found)
    }

    private func profileSwitch(
      _ profile: BrowserSettingsProfile, in page: UnseenPage
    ) -> UnseenPage.Element? {
      page.element("settings.aiAgents.profile.\(profile.id.uuidString)")
    }

    /// A row is read as one text that starts with the action.
    private func rows(of activity: SettingsAIAgentsActivityModel, in page: UnseenPage) -> [String] {
      let actions = Set(activity.records.map(\.settingsAction))
      let outcomes = Set(activity.records.map(\.outcome.settingsTitle))
      return page.texts.filter { text in
        actions.contains(where: text.hasPrefix) && outcomes.contains(where: text.contains)
      }
    }

    private func string(_ key: String) -> String { SettingsL10n.string(key) }
    private func format(_ key: String, _ value: String) -> String {
      SettingsL10n.format(key, .string(value))
    }

    // MARK: - What the page shows

    private func usedModel() throws -> SettingsAIAgentsModel {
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

    private struct Entry {
      let agent: AgentPeerKey
      var name = "Notes"
      var trust = AgentTrustTier.verifiedTeamApp
      var profile: BrowserSettingsProfile?
      let action: String
      let site: String?
      let outcome: AgentActivityOutcome

      var title: String {
        AgentMethod(rawValue: action)?.settingsTitle ?? SettingsL10n.string("Stopped by you")
      }
    }

    private func activity(_ entries: [Entry]) async throws -> SettingsAIAgentsActivityModel {
      let log = AgentActivityLog(folder: root.appending(path: "log"))
      for (index, entry) in entries.enumerated() {
        try log.append(
          AgentActivityRecord(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 60),
            agentID: entry.agent.activityID, agentDisplayName: entry.name, trustTier: entry.trust,
            profileID: (entry.profile ?? home).id, action: entry.action, originHost: entry.site,
            outcome: entry.outcome))
      }
      let activity = SettingsAIAgentsActivityModel(log: log)
      await activity.reload()
      return activity
    }

    private var personal: URL { root.appending(path: ".local/bin") }

    private func installer() throws -> ShaarCommandInstaller {
      let app = root.appending(path: "Shaar.app")
      let programs = app.appending(path: "Contents/MacOS")
      try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
      XCTAssertTrue(
        FileManager.default.createFile(
          atPath: programs.appending(path: "shaar").path, contents: Data(),
          attributes: [.posixPermissions: 0o755]))
      return ShaarCommandInstaller(app: app, folders: [personal], isInPassingPlace: false)
    }
  }
#endif
