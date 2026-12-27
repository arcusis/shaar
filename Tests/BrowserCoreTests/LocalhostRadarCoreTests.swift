// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite
struct LocalhostRadarCoreTests {
  @Test func shorthandOnlyAcceptsAnUnambiguousLoopbackPort() {
    for port in [1, 3000, 65535] {
      for suffix in ["", "/docs?q=a%20b&x=2#intro", "/@vite/client"] {
        #expect(
          NavigationInput.destination(for: " :\(port)\(suffix) ")?.absoluteString
            == "http://localhost:\(port)\(suffix)")
      }
    }
    for bad in [":", ":0", ":-1", ":65536", ":+80", ":80@evil.example", ":88x/path", ":12 34"] {
      #expect(NavigationInput.address(for: bad) == nil)
    }
    #expect(NavigationInput.address(for: "5173") == nil)
    #expect(NavigationInput.address(for: "example.org:5173")?.scheme == "https")
    #expect(NavigationInput.address(for: "localhost:3000")?.scheme == "http")
  }

  @Test func developmentPortsSurviveDisplayAndRankAheadOfLooseMatches() throws {
    for host in ["localhost", "127.0.0.1", "[::1]", "app.localhost", "dev.test"] {
      let url = URL(string: "http://\(host):5173/docs")!
      #expect(CommandText.domain(of: url) == "\(host):5173")
      var session = BrowserSession.fresh()
      for index in 0..<12 {
        _ = session.open(URL(string: "https://example.org/5173/\(index)")!)
      }
      let opened = session.open(url)
      let id = try #require(opened)
      let expected = CommandAction.tab(space: session.selectedSpaceID, tab: id)
      #expect(CommandSearch.results(for: "5173", in: session).first?.action == expected)
      let rows = CommandLauncher.sections(for: "5173", filter: nil, in: session).results
      #expect(rows.first?.action == expected)
      #expect(rows.filter { $0.action == expected }.count == 1)
      #expect(rows.count <= CommandSearch.resultLimit)
    }
    #expect(CommandText.domain(of: URL(string: "http://localhost:80")) == "localhost")
    #expect(CommandText.domain(of: URL(string: "https://localhost:443")) == "localhost")
    #expect(CommandText.domain(of: URL(string: "https://www.example.org:5173")) == "example.org")
  }

  @Test func suggestionsAndSearchShareOneActionPerServer() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "http://127.0.0.1:5173/docs")!)
    let id = try #require(opened)
    let tab = CommandAction.tab(space: session.selectedSpaceID, tab: id)
    let server = LocalhostServer(
      port: 5173, title: "Playground", framework: "Vite", runtime: "node",
      projectName: "orchard", gitBranch: "feature/ui")
    let other = LocalhostServer(port: 15173, scheme: "https")
    let sources = CommandSources(localServers: [other, server, server])
    for query in ["", "5173", "vite", "playground", "OrChArD"] {
      let sections = CommandLauncher.sections(
        for: query, filter: nil, in: session, sources: sources)
      let section = try #require(sections.first { $0.id == "local-servers" })
      let row = try #require(section.results.first { $0.action == tab })
      #expect(row.isLocalServer)
      #expect(row.subtitle == "localhost:5173 · Vite")
      #expect(sections.results.count { $0.action == tab } == 1)
      if query == "5173" { #expect(sections.results.first?.action == tab) }
    }
    let rows = CommandLauncher.sections(
      for: "15173", filter: nil, in: session, sources: sources
    ).results
    #expect(rows.first?.action == .open(other.url))
    #expect(rows.first?.isLocalServer == true)
    #expect(
      !CommandLauncher.sections(for: "", filter: nil, in: session).results.contains {
        $0.isLocalServer
      })
  }

  @Test func dottedFrameworkNameStillAllowsDomainNavigation() {
    let server = LocalhostServer(port: 3000, framework: "Next.js")
    let sections = CommandLauncher.sections(
      for: "next.js", filter: nil, in: .fresh(), sources: CommandSources(localServers: [server]))
    #expect(sections.results.first?.action == .open(URL(string: "https://next.js")!))
    #expect(sections.results.last?.localServer == server)
  }

  @Test func explicitPathsRemainNavigableAndRootDoesNotDuplicateOpen() throws {
    var session = BrowserSession.fresh()
    let server = LocalhostServer(port: 3000)
    let sources = CommandSources(localServers: [server])
    func rows(_ query: String) -> [CommandResult] {
      CommandLauncher.sections(for: query, filter: nil, in: session, sources: sources).results
    }
    #expect(rows(":3000").map(\.action) == [.open(server.url)])
    let opened = session.open(server.url)
    let id = try #require(opened)
    #expect(rows(":3000").map(\.action) == [.tab(space: session.selectedSpaceID, tab: id)])
    #expect(
      rows(":3000/api?q=1").first?.action == .open(URL(string: "http://localhost:3000/api?q=1")!))
    let api = session.open(URL(string: "http://localhost:3000/api?q=1")!)
    let apiID = try #require(api)
    #expect(
      rows(":3000/api?q=1").map(\.action) == [.tab(space: session.selectedSpaceID, tab: apiID)])
    #expect(
      rows("example.org:3000").first?.action == .open(URL(string: "https://example.org:3000")!))
  }

  @Test func normalizesIPv6LoopbackAndDeduplicatesFavoritesAndHistory() throws {
    let ipv6 = LocalhostServer(host: "::1", port: 3000)
    #expect(ipv6.host == "[::1]")
    #expect(ipv6.url.absoluteString == "http://[::1]:3000")

    var session = BrowserSession.fresh()
    let profile = session.selectedSpace.profileID
    _ = session.addSpace(name: "Work", sharingProfile: profile)
    let addedFav = session.addFavorite(
      profileID: profile, originalURL: URL(string: "http://localhost:4173")!, title: "Preview")
    let favID = try #require(addedFav)
    _ = session.addFavorite(
      profileID: profile, originalURL: URL(string: "https://example.org")!, title: "Docs")
    let notesTabID = session.open(URL(string: "https://example.org/4173-notes")!)
    let notesID = try #require(notesTabID)

    let historyEntry = try BrowserHistoryEntry(
      profileID: profile,
      payload: ["u": "http://localhost:4173", "t": "Preview", "n": 5, "v": [1000]])
    let server = LocalhostServer(port: 4173, runtime: "vite")
    let sources = CommandSources(history: [historyEntry], localServers: [server])

    let suggested = CommandLauncher.sections(for: "", filter: nil, in: session, sources: sources)
    let localSuggested = try #require(suggested.first { $0.id == "local-servers" })
    #expect(localSuggested.results.first?.action == .favorite(profile: profile, id: favID))
    #expect(localSuggested.results.first?.subtitle == "localhost:4173 · vite")
    let mostVisited = suggested.first { $0.id == "most-visited" }?.results ?? []
    #expect(!mostVisited.contains { $0.title == "Preview" })

    let searched = CommandLauncher.sections(for: "4173", filter: nil, in: session, sources: sources)
    #expect(searched.first?.id == "local-servers")
    #expect(searched.results.first?.action == .favorite(profile: profile, id: favID))
    #expect(
      searched.results.contains {
        $0.action == .tab(space: session.selectedSpaceID, tab: notesID)
      })
    #expect(
      !searched.results.contains {
        if case .history = $0.action { return true }
        return false
      })
  }
}
