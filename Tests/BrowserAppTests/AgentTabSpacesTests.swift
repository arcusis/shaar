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

  // Favorites and Spaces.
  extension AgentTabsTests {
    @Test func makesATabBehindAFavoriteAndATabAgain() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let made = try await fixture.ask(.favoriteAdd, ["tab": fixture.id(fixture.behind)])
      #expect(made["isFavorite"] == true)
      #expect(fixture.selected == fixture.front)
      let favorites = try await fixture.ask(.profiles)[0]?["favorites"]
      #expect(favorites?[0]?["url"] == "https://behind.example")
      let favorite = try #require(favorites?[0]?["id"])
      let again = await #expect(throws: AgentError.self) {
        try await fixture.ask(.favoriteAdd, ["tab": fixture.id(fixture.behind)])
      }
      #expect(again?.code == .invalidArgument)

      let removed = try await fixture.ask(.favoriteRemove, ["favorite": favorite])
      #expect(removed["removed"]?["url"] == "https://behind.example")
      #expect(fixture.space.tabs.map(\.id) == [fixture.front, fixture.behind])
      #expect(fixture.selected == fixture.front)
    }

    @Test func movesAFavoriteAndSaysThatNoMoreFit() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let most = BrowserSession.maximumFavoritesPerProfile
      for number in 1...most {
        let url = try #require(URL(string: "https://\(number).example"))
        _ = fixture.store.session.addFavorite(
          profileID: fixture.profile.id, originalURL: url, title: "F\(number)")
      }
      fixture.store.save()
      let list = try await fixture.ask(.favoriteMove, ["favorite": "f12", "index": 1])
      #expect(list.arrayValue?.prefix(3).map { $0["title"] } == ["F1", "F12", "F2"])
      let atTheEnd = try await fixture.ask(.favoriteMove, ["favorite": "F1"])
      #expect(atTheEnd.arrayValue?.last?["title"] == "F1")
      let full = await #expect(throws: AgentError.self) {
        try await fixture.ask(.favoriteAdd, ["tab": fixture.id(fixture.behind)])
      }
      #expect(full?.message.contains("\(most)") == true)
    }

    @Test func makesAndChangesASpaceWithoutShowingIt() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let shown = fixture.space.id
      let made = try await fixture.ask(
        .spaceCreate, ["name": "Trip", "color": "Rose", "symbol": "airplane"])
      #expect(made["color"] == "rose" && made["symbol"] == "airplane")
      let last = try #require(made["index"]?.intValue)
      let changed = try await fixture.ask(
        .spaceChange, ["space": "trip", "name": "Rome", "color": "#4a90d9", "index": 0])
      #expect(changed["name"] == "Rome" && changed["color"] == "#4A90D9")
      #expect(changed["symbol"] == "airplane" && changed["index"] == 0 && last > 0)
      #expect(fixture.space.id == shown)

      let studio = try fixture.host.workspace.createProfile(name: "Studio")
      _ = try await fixture.ask(.spaceChange, ["space": "Rome", "profile": "Studio"])
      let space = fixture.store.session.spaces[0]
      #expect(space.profileID == studio && space.name == "Rome")
      for wrong: [String: JSONValue] in [["color": "green"], ["symbol": "no such symbol"]] {
        let error = await #expect(throws: AgentError.self) {
          try await fixture.ask(.spaceChange, wrong.merging(["space": "Rome"]) { $1 })
        }
        #expect(error?.code == .invalidArgument)
      }
    }

    @Test func aPageWithChangesDecidesWhetherItsSpaceGoes() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = try await fixture.ask(.windowOpen)
      _ = try await fixture.ask(.spaceCreate, ["name": "Other"])
      _ = try await fixture.use(fixture.behind)
      let space = fixture.space
      fixture.runtime.asking = [fixture.behind]
      let request: [String: JSONValue] = ["space": .string(space.id.uuidString)]
      let delete = Task { try await fixture.ask(.spaceDelete, request) }
      let engine = try #require(fixture.store.engine)
      #expect(await eventually { engine.isLeaving(fixture.behind) })
      fixture.showDialog("beforeUnload", "Leave?", in: fixture.behind)
      let asked = await #expect(throws: AgentError.self) { try await delete.value }
      #expect(asked?.code == .dialogOpen)
      _ = try await fixture.ask(
        .dialog, ["tab": fixture.id(fixture.behind), "answer": "dismiss"])
      #expect(await eventually { !engine.isLeaving(fixture.behind) })
      #expect(fixture.store.session.spaces.contains { $0.id == space.id })

      fixture.runtime.asking = []
      let deleted = try await fixture.ask(.spaceDelete, request)
      #expect(deleted["tabs"]?.arrayValue?.count == 2)
      let windows = fixture.host.contexts.values.map(\.store.session)
      #expect(windows.count == 2)
      #expect(windows.allSatisfy { !$0.spaces.contains { $0.id == space.id } })
    }

    @Test func aProfileWithoutASpaceGetsItsFirstOne() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let shown = fixture.space.id
      let studio = try fixture.host.workspace.createProfile(name: "Studio")
      let tab = try await fixture.ask(
        .tabOpen, ["url": "https://new.example", "profile": "Studio"])
      let space = fixture.store.session.spaces.first { $0.profileID == studio }
      #expect(tab["space"]?.stringValue == space?.id.uuidString && space?.name == "Studio")
      #expect(fixture.space.id == shown)
      let lab = try fixture.host.workspace.createProfile(name: "Lab")
      let window = try await fixture.ask(.windowOpen, ["profile": "Lab"])
      #expect(window["profile"]?.stringValue == lab.uuidString)
    }

    @Test func theLastSpaceStays() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let spaces = fixture.store.session.spaces
      for space in spaces.dropFirst() {
        _ = try await fixture.ask(.spaceDelete, ["space": .string(space.id.uuidString)])
      }
      let last = await #expect(throws: AgentError.self) {
        try await fixture.ask(.spaceDelete, ["space": .string(spaces[0].id.uuidString)])
      }
      #expect(last?.code == .unsupported && fixture.store.session.spaces.count == 1)
    }
  }
#endif
