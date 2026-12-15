// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

// Return runs the first launcher row, so these cover which row comes first (issue #351).

private func sessionWithGmailFavoriteAndGitHubTab() throws -> (BrowserSession, UUID, UUID) {
  var session = BrowserSession.fresh()
  let profileID = session.selectedSpace.profileID
  let addedFavorite = session.addFavorite(
    profileID: profileID, originalURL: URL(string: "https://mail.google.com/mail/u/0/")!,
    title: "Inbox - alex@example.com")
  let favoriteID = try #require(addedFavorite)
  let openedTab = session.open(URL(string: "https://github.com/arcusis/shaar")!)
  let tab = try #require(openedTab)
  return (session, favoriteID, tab)
}

@Test func typedAddressOpensItInsteadOfAMatchingFavorite() throws {
  let (session, _, _) = try sessionWithGmailFavoriteAndGitHubTab()
  for address in ["google.com", "https://google.com", "localhost:3000"] {
    let results = CommandSearch.results(for: address, in: session)
    let expected = try #require(NavigationInput.address(for: address))
    #expect(results.first?.action == .open(expected))
  }
}

@Test func typedTextSearchesUnlessASiteOrTitleStartsWithIt() throws {
  let (session, _, tabID) = try sessionWithGmailFavoriteAndGitHubTab()
  let spaceID = session.selectedSpaceID

  let search = CommandSearch.results(for: "google", in: session)
  #expect(search.first?.action == .open(NavigationInput.destination(for: "google")!))

  let site = CommandSearch.results(for: "gith", in: session)
  #expect(site.first?.action == .tab(space: spaceID, tab: tabID))
  #expect(site.last?.isOpen == true)

  let title = CommandSearch.results(for: "inbox", in: session)
  #expect(title.first?.title == "Inbox - alex@example.com")
}

@Test func typedSitePrefixMatchesUppercaseWWWHost() throws {
  var session = BrowserSession.fresh()
  let opened = session.open(URL(string: "https://WWW.EXAMPLE.COM/page")!)
  let tabID = try #require(opened)

  let results = CommandSearch.results(for: "example", in: session)
  #expect(results.first?.action == .tab(space: session.selectedSpaceID, tab: tabID))
}

@Test func typedExactAddressOfAnOpenTabSwitchesToIt() throws {
  let (session, _, tabID) = try sessionWithGmailFavoriteAndGitHubTab()
  let results = CommandSearch.results(for: "github.com/arcusis/shaar", in: session)
  #expect(results.first?.action == .tab(space: session.selectedSpaceID, tab: tabID))
}

@Test func typedAddressSelectsOpenTabWithExplicitDefaultPort() throws {
  let typedAddress = URL(string: "https://example.com/docs")!
  let profile = BrowserProfile(name: "Personal")
  let spaceID = UUID()
  let tab = BrowserTab(
    url: URL(string: "https://example.com:443/docs")!, title: typedAddress.absoluteString)
  let space = BrowserSpace(
    id: spaceID, profileID: profile.id, name: "Main", symbol: "house", tint: .ocean,
    tabs: [tab])
  let session = try BrowserSession(profiles: [profile], spaces: [space], selectedSpaceID: spaceID)

  let results = CommandSearch.results(for: typedAddress.absoluteString, in: session)

  #expect(results.first?.action == .tab(space: spaceID, tab: tab.id))
}

@Test func typedAddressKeepsPathCaseWhenMatchingOpenTabs() throws {
  var session = BrowserSession.fresh()
  let openTab = session.open(URL(string: "https://EXAMPLE.com/EXAMPLE.com")!)
  let tabID = try #require(openTab)
  let typedURL = URL(string: "https://example.com/example.com")!

  let results = CommandSearch.results(for: typedURL.absoluteString, in: session)

  #expect(results.first?.action == .open(typedURL))
  #expect(results.contains { $0.action == .tab(space: session.selectedSpaceID, tab: tabID) })
}

@Test func typedAddressDoesNotMatchDifferentPathCase() throws {
  var session = BrowserSession.fresh()
  _ = session.open(URL(string: "https://EXAMPLE.COM/EXAMPLE.COM")!)
  let typed = URL(string: "https://example.com/example.com")!

  let results = CommandSearch.results(for: typed.absoluteString, in: session)
  #expect(results.first?.action == .open(typed))
}

@Test func typedExactAddressOfALateOpenTabSwitchesToIt() throws {
  let profile = BrowserProfile(name: "Personal")
  let spaceID = UUID()
  let tabs = (1...9).map { index in
    BrowserTab(
      url: URL(string: "https://example.com/target-\(index)")!, title: "Target \(index)")
  }
  let exactTab = BrowserTab(url: URL(string: "https://example.com/target")!, title: "Target")
  let space = BrowserSpace(
    id: spaceID, profileID: profile.id, name: "Main", symbol: "house", tint: .ocean,
    tabs: tabs + [exactTab])
  let session = try BrowserSession(
    profiles: [profile], spaces: [space], selectedSpaceID: spaceID)

  let results = CommandSearch.results(for: "example.com/target", in: session)

  #expect(results.count == 10)
  #expect(results.first?.action == .tab(space: spaceID, tab: exactTab.id))
}

@Test func typedAddressKeepsDistinctTrailingSlashPathAsOpenDefault() throws {
  var session = BrowserSession.fresh()
  let openTab = session.open(URL(string: "https://example.com/docs/")!)
  let tabID = try #require(openTab)
  let address = "https://example.com/docs"

  let results = CommandSearch.results(for: address, in: session)

  #expect(results.first?.action == .open(URL(string: address)!))
  #expect(results.contains { $0.action == .tab(space: session.selectedSpaceID, tab: tabID) })
  #expect(
    CommandText.sameAddress(
      URL(string: "https://example.com/"), URL(string: "https://example.com")!))
}

@Test func typedAddressSwitchesToTabOpenOnAFragmentOfTheSamePage() throws {
  var session = BrowserSession.fresh()
  let openTab = session.open(URL(string: "https://example.com/doc#intro")!)
  let tabID = try #require(openTab)

  let results = CommandSearch.results(for: "example.com/doc", in: session)

  #expect(results.first?.action == .tab(space: session.selectedSpaceID, tab: tabID))
}

@Test func sameAddressAndPageKeyIgnoreFragmentsButNotQueries() {
  let page = URL(string: "https://example.com/doc")!
  #expect(CommandText.sameAddress(URL(string: "https://example.com/doc#intro"), page))
  #expect(!CommandText.sameAddress(URL(string: "https://example.com/doc?a=1"), page))
  #expect(CommandText.pageKey("https://example.com/#top") == "https://example.com")
  #expect(CommandText.pageKey("https://example.com/?next=/") == "https://example.com/?next=/")
}

@Test func launcherSectionsPutOpenFirstWhenItIsTheDefaultRow() throws {
  let (session, _, _) = try sessionWithGmailFavoriteAndGitHubTab()
  let sections = CommandLauncher.sections(
    for: "google.com", filter: nil, in: session, sources: CommandSources())
  #expect(sections.first?.id == "open")
}

@Test func launcherPutsGoogleSearchFirstEvenWhenTextMatchesATitle() throws {
  let (session, _, _) = try sessionWithGmailFavoriteAndGitHubTab()
  let sections = CommandLauncher.sections(
    for: "inbox", filter: nil, in: session, sources: CommandSources())
  #expect(sections.first?.id == "open")
  #expect(
    sections.first?.results.first?.action
      == .open(
        NavigationInput.destination(for: "inbox")!))
}

@Test func typedURLCompletesFromRecentHistory() throws {
  let session = BrowserSession.fresh()
  let profileID = session.selectedSpace.profileID
  let now = Date().timeIntervalSince1970 * 1000
  let history = try BrowserHistoryEntry(
    profileID: profileID,
    payload: [
      "u": "https://github.com/arcusis/shaar", "t": "Shaar", "n": NSNumber(value: 3),
      "v": [NSNumber(value: now)],
    ])
  var sources = CommandSources()
  sources.history = [history]

  let sections = CommandLauncher.sections(
    for: "github.com", filter: nil, in: session, sources: sources)

  #expect(
    sections.first?.results.first?.action == .open(URL(string: "https://github.com/arcusis/shaar")!)
  )
}
