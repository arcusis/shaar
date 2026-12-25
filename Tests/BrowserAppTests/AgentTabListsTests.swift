// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  // What an agent finds, and how it names it.
  extension AgentTabsTests {
    @Test func listsTheLastDownloadsOfAProfile() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      let studio = try fixture.host.workspace.createProfile(name: "Studio")
      let model = try #require(fixture.host.contexts.values.first).engine.downloads
      model.changed(download("old.zip", start: 1), profileID: fixture.profile.id)
      model.changed(download("new.zip", start: 3, total: -1), profileID: fixture.profile.id)
      model.changed(download("studio.zip", start: 2, isPaused: true), profileID: studio)

      let all = try await fixture.ask(.downloads)
      #expect(names(in: all) == ["new.zip", "studio.zip", "old.zip"])
      #expect(all[0]?["size"] == nil && all[2]?["size"] == 20)
      #expect(all[1]?["state"] == "paused" && all[2]?["state"] == "downloading")
      #expect(all[2]?["received"] == 10 && all[2]?["path"] == "/tmp/old.zip")

      #expect(try await names(in: fixture.ask(.downloads, ["limit": 1])) == ["new.zip"])
      #expect(try await names(in: fixture.ask(.downloads, ["profile": "studio"])) == ["studio.zip"])
    }

    private func download(
      _ name: String, start: Double, total: Double = 20, isPaused: Bool = false
    ) -> [String: Any] {
      [
        "id": UUID().uuidString.lowercased(), "filename": name, "path": "/tmp/\(name)",
        "url": "https://example.test/\(name)", "state": "downloading", "paused": isPaused,
        "dangerous": false, "offTheRecord": false, "received": 10.0, "total": total,
        "startTime": start,
      ]
    }

    private func names(in list: JSONValue) -> [String?] {
      (list.arrayValue ?? []).map { $0["name"]?.stringValue }
    }

    @Test func opensATabInASpaceByItsNameUnlessSeveralHaveIt() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      func addSpace() throws -> JSONValue {
        let before = Set(fixture.store.session.spaces.map(\.id))
        #expect(
          fixture.store.createSpace(
            name: "Notes", sharingProfile: fixture.profile.id, tint: .ocean))
        let new = fixture.store.session.spaces.first { !before.contains($0.id) }
        return .string(try #require(new).id.uuidString)
      }
      func open(in space: JSONValue) async throws -> JSONValue? {
        try await fixture.ask(.tabOpen, ["url": "https://new.example", "space": space])["space"]
      }
      let first = try addSpace()
      #expect(try await open(in: "notes") == first)
      let second = try addSpace()
      #expect(try await open(in: second) == second)
      do {
        _ = try await open(in: "notes")
        Issue.record("Two spaces have this name.")
      } catch {
        let error = AgentError(error)
        #expect(error.code == .invalidArgument && error.message.contains("Use the id"))
      }
    }

    @Test func listsAFavoriteOnceItIsOpen() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = try await fixture.use(fixture.front)
      #expect(fixture.store.addCurrentPageAsFavorite())
      let page = try #require(fixture.store.session.favoritePages.first).tab.id
      let tabs = try await fixture.ask(.tabList)
      #expect(tabs.arrayValue?.count == 2)
      #expect(tabs[0]?["id"] == fixture.id(page) && tabs[0]?["isFavorite"] == true)
      #expect(tabs[0]?["space"] == nil && tabs[1]?["isFavorite"] == nil)
      let move = Task { try await fixture.ask(.tabMove, ["tab": fixture.id(page)]) }
      await #expect(throws: AgentError.self) { try await move.value }
    }

    @Test func listsTheNameThatTheUserGaveATab() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      _ = fixture.store.session.renameTab(fixture.behind, to: "Invoices")
      let tabs = try await fixture.ask(.tabList).arrayValue ?? []
      let named = tabs.filter { $0["name"] != nil }
      #expect(named.map { $0["id"] } == [fixture.id(fixture.behind)])
      #expect(named.first?["name"] == "Invoices" && named.first?["title"] != "Invoices")
    }

    @Test func saysThatShaarIsClosing() async throws {
      let fixture = try AgentTabsFixture()
      defer { fixture.cleanUp() }
      fixture.runtime.quits = true
      defer { fixture.runtime.quits = false }
      do {
        _ = try await fixture.ask(.tabList)
        Issue.record("Nothing is listed while Shaar closes.")
      } catch {
        #expect(AgentError(error).code == .notRunning)
      }
    }
  }
#endif
