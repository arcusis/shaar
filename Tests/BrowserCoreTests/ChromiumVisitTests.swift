// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite struct ChromiumVisitTests {
  private func visit(_ addresses: String..., from opener: ChromiumVisit? = nil) throws
    -> ChromiumVisit
  {
    var visit = ChromiumVisit()
    visit.shaarOpensAddress()
    if let opener { visit.opens(from: opener) }
    for address in addresses { visit.arrives(at: try #require(URL(string: address))) }
    return visit
  }

  private func moves(_ visit: ChromiumVisit) -> Bool { visit.mayMove(by: PageEngineRules()) }

  @Test func aLinkFromAnotherSiteMoves() throws {
    #expect(moves(try visit("https://example.com/", "https://www.netflix.com/title/1")))
    #expect(moves(try visit("https://open.spotify.com/track/1")))
  }

  @Test(arguments: [
    ("https://accounts.spotify.com/login", "https://open.spotify.com/"),
    ("https://www.spotify.com/", "https://open.spotify.com/"),
    ("https://login.tidal.com/", "https://listen.tidal.com/"),
    ("https://www.amazon.co.uk/ap/signin", "https://www.primevideo.com/"),
    ("https://www.amazon.com/", "https://www.amazon.com/gp/video"),
    ("https://idmsa.apple.com/", "https://music.apple.com/"),
  ])
  func aPageOfTheSameCompanyKeepsTheTabInChromium(_ first: String, _ player: String) throws {
    #expect(!moves(try visit(first, player)))
    #expect(!moves(try visit(first, "https://accounts.example.com/", player)))
  }

  @Test func aSignInThatLeavesAndReturnsStaysInChromium() throws {
    #expect(
      !moves(
        try visit(
          "https://example.com/", "https://www.netflix.com/login", "https://login.example.org/",
          "https://www.netflix.com/browse")))
  }

  @Test func anotherCompanyUnderTheSameCountryEndingDoesNotCount() throws {
    #expect(moves(try visit("https://news.example.co.uk/", "https://www.amazon.co.uk/gp/video")))
  }

  @Test func aNewTabRemembersThePageThatOpenedIt() throws {
    let signedIn = try visit("https://www.spotify.com/")
    #expect(!moves(try visit("https://open.spotify.com/", from: signedIn)))
    let news = try visit("https://news.example/")
    #expect(moves(try visit("https://open.spotify.com/", from: news)))
  }

  @Test func onlyOneMoveForEachAddressThatShaarOpened() throws {
    let netflix = try #require(URL(string: "https://www.netflix.com/"))
    let deezer = try #require(URL(string: "https://www.deezer.com/"))
    var visit = try visit("https://example.com/")
    visit.arrives(at: netflix)
    visit.moves()
    visit.arrives(at: deezer)
    #expect(!moves(visit))
    visit.shaarOpensAddress()
    visit.arrives(at: deezer)
    #expect(moves(visit))
  }

  @Test func theUsersChoiceAndTheSwitchDecideForLinksToo() throws {
    let visit = try visit("https://example.com/", "https://www.netflix.com/")
    var choices = PageEngineChoices()
    choices.choose(.chromium, for: try #require(visit.address))
    #expect(!visit.mayMove(by: PageEngineRules(choices: choices)))
    #expect(!visit.mayMove(by: PageEngineRules(usesList: false)))
  }

  @Test func thePageBeforeSurvivesReloadsAndNewAddresses() throws {
    var visit = try visit("https://example.com/", "https://www.netflix.com/")
    visit.arrives(at: try #require(visit.address))
    #expect(visit.earlier?.host() == "example.com")
    visit.shaarOpensAddress()
    visit.arrives(at: try #require(URL(string: "https://www.deezer.com/")))
    #expect(visit.earlier?.host() == "www.netflix.com")
  }
}
