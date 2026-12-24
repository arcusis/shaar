// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  // Moving, pinning and closing many tabs, and folders.
  extension AgentTabsTests {
    @Test func putsManyTabsIntoAFolderAndKeepsThemWithoutIt() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let both: JSONValue = [fixture.id(fixture.behind), fixture.id(fixture.front)]
      let made = try await fixture.ask(.folderCreate, ["name": "Travel"])
      let folder = try #require(made["id"])
      #expect(made["space"]?.stringValue == fixture.space.id.uuidString)

      #expect(try await fixture.ask(.tabMove, ["tab": both, "folder": "travel"]) == ["moved": 2])
      let tabs = try await fixture.ask(.tabList).arrayValue ?? []
      #expect(tabs.map { $0["id"] } == [fixture.id(fixture.behind), fixture.id(fixture.front)])
      #expect(tabs.allSatisfy { $0["folder"] == folder && $0["isPinned"] == nil })

      _ = try await fixture.ask(.folderRename, ["folder": folder, "name": "Trips"])
      let space = try await fixture.ask(.profiles)[0]?["spaces"]?[0]
      #expect(space?["folders"] == [["id": folder, "name": "Trips"]])

      let deleted = try await fixture.ask(.folderDelete, ["folder": "Trips"])
      #expect(deleted == ["deleted": folder, "tabs": both])
      #expect(fixture.space.tabs.map(\.folderID) == [nil, nil] && fixture.space.folders.isEmpty)
      #expect(fixture.selected == fixture.front)
    }

    @Test func pinsAndUnpinsATab() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let tab = fixture.id(fixture.behind)
      let pinned = try await fixture.ask(.tabMove, ["tab": tab, "pinned": true])
      #expect(pinned["isPinned"] == true)
      #expect(fixture.space.tabs.map(\.id) == [fixture.behind, fixture.front])
      let loose = try await fixture.ask(.tabMove, ["tab": tab, "pinned": false, "index": 0])
      #expect(loose["isPinned"] == nil)
      _ = try await fixture.ask(.folderCreate, ["name": "Mail", "pinned": true])
      let inside = try await fixture.ask(.tabMove, ["tab": tab, "folder": "Mail"])
      #expect(inside["isPinned"] == true && inside["folder"] != nil)
      let error = await #expect(throws: AgentError.self) {
        try await fixture.ask(.tabMove, ["tab": tab, "folder": "Mail", "pinned": false])
      }
      #expect(error?.code == .invalidArgument)
      let out = try await fixture.ask(.tabMove, ["tab": tab, "folder": ""])
      #expect(out["isPinned"] == true && out["folder"] == nil)
    }

    @Test func movesAndClosesAllOrNone() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let (front, behind) = (fixture.id(fixture.front), fixture.id(fixture.behind))
      let unknown = UUID().uuidString
      for method in [AgentMethod.tabMove, .tabClose] {
        let error = await #expect(throws: AgentError.self) {
          try await fixture.ask(method, ["tab": [behind, .string(unknown)]])
        }
        #expect(error?.code == .tabNotFound && error?.message.contains(unknown) == true)
      }
      for none: JSONValue in [[], [front, front]] {
        let error = await #expect(throws: AgentError.self) {
          try await fixture.ask(.tabClose, ["tab": none])
        }
        #expect(error?.code == .invalidArgument)
      }
      #expect(fixture.space.tabs.map(\.id) == [fixture.front, fixture.behind])
      _ = try await fixture.use(fixture.front)
      #expect(try await fixture.ask(.tabClose, ["tab": [front, behind]]) == ["closed": 2])
      #expect(fixture.space.tabs.isEmpty)
    }

    @Test func aTabOfAnotherWindowGoesIntoAFolderThere() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let window = try await fixture.ask(.windowOpen, ["url": "https://new.example"])
      let there = window["id"] ?? .null
      _ = try await fixture.ask(.folderCreate, ["name": "Travel"])
      let moved = try await fixture.ask(
        .tabMove, ["tab": [fixture.id(fixture.behind)], "window": there, "folder": "Travel"])
      #expect(moved["window"] == there && moved["folder"] != nil)
      #expect(fixture.store.session.page(forTabID: fixture.behind) == nil)
    }

    @Test func aPinnedTabKeepsTheOthersInTheirWindowToo() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let window = try await fixture.ask(.windowOpen, ["url": "https://new.example"])
      let (behind, front) = (fixture.id(fixture.behind), fixture.id(fixture.front))
      _ = try await fixture.ask(.tabMove, ["tab": front, "pinned": true])
      let before = fixture.store.session
      let move = await #expect(throws: AgentError.self) {
        try await fixture.ask(
          .tabMove, ["tab": [behind, front], "window": window["id"] ?? .null])
      }
      #expect(move?.code == .unsupported)
      #expect(fixture.store.session == before)
    }

    @Test func leavesTheSidebarAloneWhileTheWindowAsks() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.store.sheet = .downloads(profileID: fixture.profile.id)
      let before = fixture.store.session
      let move = await #expect(throws: AgentError.self) {
        try await fixture.ask(.tabMove, ["tab": fixture.id(fixture.behind), "index": 0])
      }
      let create = await #expect(throws: AgentError.self) {
        try await fixture.ask(.folderCreate, ["name": "Travel"])
      }
      #expect(move?.code == .unsupported && create?.code == .unsupported)
      #expect(fixture.store.session == before)
    }
  }
#endif
