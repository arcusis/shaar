// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import BrowserTestSupport
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  extension AgentTabsTests {
    @Test func workspaceForwardsOrdinaryRequestsAndPageWork() async throws {
      let f = try AgentTabsFixture()
      defer { f.cleanUp() }
      let workspace = AgentWorkspace(tabs: f.tabs, defaults: .standard)
      let names = try await workspace.answer(AgentRequest(.profiles))
      let profiles = try await f.ask(.profiles)
      #expect(names == profiles)
      let tab = f.behind.uuidString
      let used = try await workspace.use(tab, by: nil) { .string($0.tabID) }
      let watched = try await workspace.watch(tab, by: nil) { .string($0.tabID) }
      #expect(used == f.id(f.behind) && watched == used && f.selected == f.front)
    }

    @Test func nestedFoldersFollowTheirParentAndRejectCycles() async throws {
      let f = try AgentTabsFixture()
      defer { f.cleanUp() }
      let root = try await f.ask(.folderCreate, ["name": "Trips", "pinned": true])
      let child = try await f.ask(.folderCreate, ["name": "Rail", "parentFolder": "Trips"])
      #expect(child["parentFolder"] == root["id"] && child["isPinned"] == true)
      let leaf = try await f.ask(.folderCreate, ["name": "Tickets"])
      let tab = f.id(f.behind)
      _ = try await f.ask(.tabMove, ["tab": tab, "folder": "Tickets"])
      let moved = try await f.workspace(.folderMove, ["folder": "Tickets", "parentFolder": "Rail"])
      #expect(moved["parentFolder"] == child["id"])
      let before = f.space.folders
      for name: JSONValue in ["Tickets", "Trips"] {
        let error = await #expect(throws: AgentError.self) {
          try await f.workspace(.folderMove, ["folder": "Trips", "parentFolder": name])
        }
        #expect(error?.code == .invalidArgument)
      }
      await #expect(throws: AgentError.self) {
        try await f.ask(.folderCreate, ["name": "X", "parentFolder": "Rail", "pinned": false])
      }
      #expect(f.space.folders == before)
      let listed = try await f.ask(.profiles)[0]?["spaces"]?[0]?["folders"]?.arrayValue
      #expect(listed?.first { $0["id"] == leaf["id"] }?["parentFolder"] == child["id"])
      let inside = try await f.ask(.tabList).arrayValue?.first { $0["id"] == tab }
      #expect(inside?["folder"] == leaf["id"] && inside?["isPinned"] == true)
      let outside = try await f.ask(.tabMove, ["tab": tab, "folder": "", "pinned": false])
      #expect(outside["folder"] == nil && outside["isPinned"] == nil)
      let top = try await f.workspace(
        .folderMove, ["folder": "Rail", "parentFolder": "", "pinned": false])
      #expect(top["parentFolder"] == nil && top["isPinned"] == nil)
      #expect(try await f.workspace(.folderMove, ["folder": "Rail", "parentFolder": ""]) == top)
      #expect(f.selected == f.front)
    }

    @Test func movesLocalTabsWithTheTreeInEveryWindow() async throws {
      let f = try AgentTabsFixture()
      defer { f.cleanUp() }
      let home = try await f.ask(.spaceCreate, ["name": "Other"])
      _ = try await f.ask(.folderCreate, ["name": "Parent", "space": "Other"])
      let child = try await f.ask(.folderCreate, ["name": "Child"])
      let window = try await f.ask(.windowOpen, ["url": "https://other.example"])
      let other = try #require(window["id"])
      let second = try #require(try await f.ask(.tabList, ["window": other])[0]?["id"])
      let tabs: JSONValue = [second, f.id(f.behind)]
      _ = try await f.ask(.tabMove, ["tab": tabs, "folder": "Child"])
      let move: [String: JSONValue] = ["folder": "Child", "parentFolder": "Parent"]
      f.inUse.stop(f.behind)
      await #expect(throws: AgentError.self) { try await f.workspace(.folderMove, move) }
      f.inUse.allow(f.behind)
      let result = try await f.workspace(.folderMove, move)
      #expect(result["space"] == home["id"])
      let listed = try await f.ask(.tabList).arrayValue ?? []
      for id in [second, f.id(f.behind)] {
        let tab = listed.first { $0["id"] == id }
        #expect(tab?["folder"] == child["id"] && tab?["space"] == home["id"])
      }
      #expect(f.selected == f.front)
    }

    @Test func managesProfilesAndSpacesWithoutRaisingAWindow() async throws {
      let f = try AgentTabsFixture()
      defer { f.cleanUp() }
      let original = f.id(f.profile.id)
      let other = try #require(f.store.session.profiles.last)
      try f.host.workspace.deleteProfile(other.id, movingSpacesTo: nil)
      let last = await #expect(throws: AgentError.self) {
        try await f.workspace(.profileDelete, ["profile": original])
      }
      #expect(last?.code == .unsupported && f.runtime.deleted.isEmpty)
      await #expect(throws: AgentError.self) {
        try await f.workspace(.profileCreate, ["name": " "])
      }
      let created = try await f.workspace(.profileCreate, ["name": " Work "])
      let id = try #require(created["id"])
      #expect(created["name"] == "Work")
      let renamed = try await f.workspace(.profileRename, ["profile": "work", "name": "Studio"])
      #expect(renamed == ["id": id, "name": "Studio"])
      let window = try await f.workspace(.profileOpen, ["profile": id])
      #expect(window["profile"] == id && f.selected == f.front)
      let space = try #require(window["space"])
      let change = try await f.workspace(.spaceRename, ["space": space, "name": "Design"])
      #expect(change["name"] == "Design")
      let selected = try await f.workspace(.spaceSwitch, ["space": "Design"])
      #expect(selected["profile"] == id)
      #expect(try await f.workspace(.profileSwitch, ["profile": id]) == selected)
      let back = try await f.workspace(.profileSwitch, ["profile": original])
      #expect(back["profile"] == original && f.selected == f.front)
      await #expect(throws: AgentError.self) {
        try await f.workspace(.profileDelete, ["profile": id, "moveSpacesTo": id])
      }
      let deleted = try await f.workspace(
        .profileDelete, ["profile": id, "moveSpacesTo": original])
      #expect(deleted == ["deleted": id])
      #expect(f.runtime.deleted == [id.stringValue ?? ""])
      #expect(f.store.session.spaces.first { $0.name == "Design" }?.profileID == f.profile.id)
      #expect(try await f.ask(.profiles).arrayValue?.count == 1)
      #expect(f.runtime.windows.values.allSatisfy { !$0.isVisible })
    }

    @Test func switchingIntoANewProfileAndRemovingItClearsItsSettings() async throws {
      let f = try AgentTabsFixture()
      defer { f.cleanUp() }
      let original = f.id(f.profile.id)
      let created = try await f.workspace(.profileCreate, ["name": "Secondary"])
      let id = try #require(created["id"])
      let chosen = try await f.workspace(.profileSwitch, ["profile": id])
      #expect(chosen["profile"] == id && f.space.name == "Secondary")
      let profile = f.space.profileID
      _ = try await f.workspace(.settingsSet, ["key": "searchEngine", "value": "kagi"])
      #expect(f.host.preferences.searchEngine(for: profile) == .kagi)
      _ = try await f.workspace(.profileSwitch, ["profile": original])
      _ = try await f.workspace(.profileDelete, ["profile": id])
      #expect(!f.store.session.spaces.contains { $0.profileID == profile })
      #expect(f.host.preferences.searchEngine(for: profile) == .google)
      let missing = await #expect(throws: AgentError.self) {
        try await f.workspace(.settingsList, ["profile": id])
      }
      #expect(missing?.code == .profileNotFound)
    }

    @Test func workspaceActionsLeavePrivateWindowsAlone() async throws {
      let f = try AgentTabsFixture()
      defer { f.cleanUp() }
      f.host.perform(.newPrivateWindow)
      let owner = try #require(f.host.privateWindowOwners.first)
      let id = f.id(f.profile.id)
      _ = try await f.workspace(.profileCreate, ["name": "Studio"])
      let error = await #expect(throws: AgentError.self) {
        try await f.workspace(
          .profileSwitch, ["profile": "Studio", "window": .string(owner.windowID)])
      }
      #expect(error?.code == .windowNotFound)
      let refused = await #expect(throws: AgentError.self) {
        try await f.workspace(.profileDelete, ["profile": id])
      }
      #expect(refused?.code == .unsupported && f.runtime.deleted.isEmpty)
      #expect(f.host.privateWindowOwners.count == 1)
    }

    @Test func appliesEnginePreferencesAndResetsDownloads() async throws {
      let f = try AgentTabsFixture()
      defer { f.cleanUp() }
      let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let set = try await f.workspace(
        .settingsSet, ["key": "downloadDirectory", "value": .string(folder.path)])
      #expect(set["value"]?.stringValue?.hasSuffix(folder.lastPathComponent) == true)
      let reset = try await f.workspace(.settingsSet, ["key": "downloadDirectory", "value": ""])
      #expect(reset["value"] == .null)
      let cookies = try await f.workspace(
        .settingsSet, ["key": "thirdPartyCookiesBlocked", "value": true])
      #expect(cookies["value"] == true)
      let current = try await f.workspace(.settingsGet, ["key": "thirdPartyCookiesBlocked"])
      #expect(cookies == current)
    }

    @Test func settingsRoundTripTypedValuesAndScope() async throws {
      let f = try AgentTabsFixture()
      defer { f.cleanUp() }
      let suite = "WorkspaceTests.\(UUID())"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let profile = try f.host.workspace.createProfile(name: "Other")
      let values: [String: JSONValue] = [
        "sidebarInitiallyVisible": false, "opensListedSitesInWebKit": false,
        "searchEngine": "duckDuckGo", "httpsOnlyMode": false, "historyKeepTime": "forever",
        "sleepInactiveTabs": false, "sleepTimeoutMinutes": 30, "neverSleepHosts": "example.com",
        "language": "en", "inspectorSourceEditor": "zed", "externalLinksInMainWindow": true,
        "startFresh": true, "warnBeforeQuit": true, "developmentModeEnabled": false,
        "offerToSaveCardsAndAddresses": false,
      ]
      for (name, value) in values {
        let key = JSONValue.string(name)
        let set = try await f.workspace(
          .settingsSet, ["key": key, "value": value, "profile": "Other"], defaults)
        let get = try await f.workspace(
          .settingsGet, ["key": key, "profile": f.id(profile)], defaults)
        #expect(set == get && get == ["key": key, "value": value])
      }
      let list = try await f.workspace(.settingsList, [:], defaults)
      #expect(list["sidebarInitiallyVisible"] == false && list["sleepTimeoutMinutes"] == 30)
      #expect(list["searchEngine"] == "google" && list["httpsOnlyMode"] == true)
      #expect(f.host.preferences.searchEngine(for: profile) == .duckDuckGo)
      #expect(!f.host.preferences.httpsOnlyModeEnabled(for: profile))
      #expect(defaults.integer(forKey: SleepingTabPreferences.timeoutMinutesKey) == 30)
      #expect(list[AgentStart.setting] == nil && list["accounts"] == nil)
      let invalid: [String: JSONValue] = [
        "unknown": "value", "sleepTimeoutMinutes": -2, "sidebarInitiallyVisible": "true",
        "appearance": "invalid", "searchEngine": true, "neverSleepHosts": 1,
        "downloadDirectory": "relative", "thirdPartyCookiesBlocked": 1,
      ]
      for (key, value) in invalid {
        let error = await #expect(throws: AgentError.self) {
          try await f.workspace(.settingsSet, ["key": .string(key), "value": value], defaults)
        }
        #expect(error?.code == .invalidArgument)
      }
      #expect(try await f.workspace(.settingsList, [:], defaults) == list)
      await #expect(throws: AgentError.self) {
        try await f.workspace(.settingsGet, ["key": "unknown"], defaults)
      }
    }
  }

  extension AgentTabsFixture {
    fileprivate func workspace(
      _ action: AgentCommand.Action, _ options: [String: JSONValue],
      _ defaults: UserDefaults = .standard
    ) async throws -> JSONValue {
      let texts = AgentLongTexts()
      let page = AgentPages(engine: engine, texts: texts)
      let service = AgentService(
        tabs: AgentWorkspace(tabs: tabs, defaults: defaults), page: page, tools: page, texts: texts)
      var params = options
      params["action"] = .string(action.rawValue)
      let response = await service.answer(AgentRequest(.profiles, params))
      if let error = response.error { throw error }
      return try #require(response.result)
    }
  }
#endif
