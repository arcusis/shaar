// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite struct PageEngineRulesTests {
  private func engine(_ address: String, choices: PageEngineChoices = .init()) throws -> PageEngine
  {
    PageEngineRules(choices: choices).engine(for: try #require(URL(string: address)))
  }

  private func choices(_ picks: [(String, PageEngine)]) throws -> PageEngineChoices {
    var choices = PageEngineChoices()
    for (address, engine) in picks {
      choices.choose(engine, for: try #require(URL(string: address)))
    }
    return choices
  }

  // MARK: Built-in list

  @Test(arguments: [
    "https://www.netflix.com/watch/1", "https://netflix.com", "http://netflix.com/",
    "https://www.disneyplus.com/home", "https://play.hbomax.com/", "https://www.max.com/",
    "https://www.primevideo.com/detail/1", "https://www.amazon.com/gp/video/detail/1",
    "https://www.amazon.co.uk/gp/video", "https://music.amazon.com/", "https://music.amazon.de/",
    "https://tv.apple.com/show/1", "https://music.apple.com/", "https://open.spotify.com/track/1",
    "https://listen.tidal.com/", "https://www.deezer.com/en/album/1", "https://www.dazn.com/home",
    "https://www.hotstar.com/in", "https://www.rakuten.tv/es", "https://www.skyshowtime.com/watch",
    "https://www.nowtv.com/watch", "https://www.amazon.com.br/gp/video",
    "https://www.amazon.com.mx/gp/video",
  ])
  func playersOpenInWebKit(_ address: String) throws {
    #expect(try engine(address) == .webKit)
  }

  @Test(arguments: [
    "https://www.spotify.com/account", "https://www.apple.com/", "https://www.amazon.com/",
    "https://www.amazon.com/dp/1", "https://jobs.netflix.com/", "https://tidal.com/pricing",
    "https://example.com/watch/netflix.com",
  ])
  func theRestOfACompanyStaysInChromium(_ address: String) throws {
    #expect(try engine(address) == .chromium)
  }

  @Test(arguments: [
    "https://accounts.spotify.com/authorize?client_id=1", "https://login.tidal.com/",
    "https://connect.deezer.com/oauth/auth.php", "https://appleid.apple.com/auth/authorize",
    "https://www.amazon.com/ap/signin", "https://accounts.google.com/",
  ])
  func signInHostsStayInChromium(_ address: String) throws {
    #expect(try engine(address) == .chromium)
  }

  @Test(arguments: [
    "https://netflix.com.example.com/", "https://notnetflix.com/", "https://netflix.co/",
    "https://www-netflix.com/", "https://www.www.netflix.com/", "https://www.netflix.com../",
    "https://netfl\u{0456}x.com/", "https://xopen.spotify.com/", "https://open-spotify.com/",
    "https://primevideo.com.example/gp/video", "https://example.com/gp/video",
  ])
  func lookAlikeHostsAreNotPlayers(_ address: String) throws {
    #expect(try engine(address) == .chromium)
  }

  @Test(arguments: [
    "HTTPS://WWW.NETFLIX.COM/", "https://Open.Spotify.Com/", "https://www.netflix.com./watch/1",
    "https://WWW.AMAZON.COM./gp/video/detail/1",
  ])
  func upperCaseAndTrailingDotNameTheSameHost(_ address: String) throws {
    #expect(try engine(address) == .webKit)
  }

  @Test func onlyTheUsualPortIsAPlayer() throws {
    #expect(try engine("https://www.netflix.com:443/") == .webKit)
    #expect(try engine("http://www.netflix.com:80/") == .webKit)
    #expect(try engine("https://www.netflix.com:8443/") == .chromium)
    #expect(try engine("https://www.netflix.com:80/") == .chromium)
    #expect(try engine("http://www.netflix.com:443/") == .chromium)
  }

  @Test func userInfoNeverNamesTheHost() throws {
    #expect(try engine(user: "www.netflix.com", password: nil, host: "example.com") == .chromium)
    #expect(try engine(user: "www.netflix.com", password: "443", host: "example.com") == .chromium)
    #expect(try engine(user: "example.com", password: nil, host: "www.netflix.com") == .webKit)
  }

  private func engine(user: String, password: String?, host: String) throws -> PageEngine {
    var parts = URLComponents()
    parts.scheme = "https"
    parts.user = user
    parts.password = password
    parts.host = host
    parts.path = "/"
    return PageEngineRules().engine(for: try #require(parts.url))
  }

  @Test func aSectionMatchesWholePathPartsOnly() throws {
    #expect(try engine("https://www.amazon.com/gp/video/") == .webKit)
    #expect(try engine("https://www.amazon.com/gp/video?ref=1") == .webKit)
    #expect(try engine("https://www.amazon.com/gp/videogames") == .chromium)
    #expect(try engine("https://www.amazon.com/gp/video/../cart") == .chromium)
    #expect(try engine("https://www.amazon.com/gp%2Fvideo") == .chromium)
    #expect(try engine("https://www.amazon.com/s?k=/gp/video") == .chromium)
  }

  @Test(arguments: [
    "about:blank", "file:///www.netflix.com/", "chrome://netflix.com/", "ftp://netflix.com/",
    "blob:https://www.netflix.com/1", "data:text/html,netflix.com",
  ])
  func onlyWebPagesArePlayers(_ address: String) throws {
    #expect(try engine(address) == .chromium)
  }

  // MARK: The user's choices

  @Test func aChoiceWinsOverTheList() throws {
    let choices = try choices([
      ("https://www.netflix.com/browse", .chromium), ("https://video.example/", .webKit),
    ])
    #expect(try engine("https://netflix.com/watch/1", choices: choices) == .chromium)
    #expect(try engine("https://WWW.video.example./2", choices: choices) == .webKit)
    #expect(try engine("https://www.disneyplus.com/", choices: choices) == .webKit)
  }

  @Test func aChoiceCoversEveryPlayerOfTheService() throws {
    let choices = try choices([
      ("https://www.max.com/", .chromium), ("https://www.amazon.de/gp/video", .chromium),
    ])
    #expect(try engine("https://play.hbomax.com/", choices: choices) == .chromium)
    #expect(try engine("https://www.primevideo.com/", choices: choices) == .chromium)
    #expect(try engine("https://www.amazon.com/gp/video", choices: choices) == .chromium)
    #expect(try engine("https://music.amazon.de/", choices: choices) == .webKit)
  }

  @Test func aChoiceStopsAtItsOwnHost() throws {
    let choices = try choices([
      ("https://video.example/", .webKit), ("https://www.amazon.com/dp/1", .webKit),
    ])
    #expect(try engine("https://accounts.video.example/", choices: choices) == .chromium)
    #expect(try engine("https://notvideo.example/", choices: choices) == .chromium)
    #expect(try engine("https://video.example.org/", choices: choices) == .chromium)
    #expect(try engine("https://www.amazon.com/cart", choices: choices) == .webKit)
    #expect(try engine("https://www.amazon.de/cart", choices: choices) == .chromium)
  }

  @Test func aSiteChoiceAlsoDecidesItsPlayerSection() throws {
    var choices = try choices([("https://www.amazon.com/dp/1", .chromium)])
    #expect(try engine("https://www.amazon.com/gp/video", choices: choices) == .chromium)
    #expect(try engine("https://www.primevideo.com/", choices: choices) == .webKit)
    let player = try #require(URL(string: "https://www.amazon.com/gp/video"))
    choices.choose(.webKit, for: player)
    #expect(try engine("https://www.amazon.com/gp/video", choices: choices) == .webKit)
    #expect(try engine("https://www.amazon.com/dp/1", choices: choices) == .chromium)
  }

  @Test func removingAChoiceReturnsToTheList() throws {
    let player = try #require(URL(string: "https://www.netflix.com/"))
    var choices = try choices([("https://netflix.com/", .chromium)])
    #expect(choices.engine(for: player) == .chromium)
    choices.choose(nil, for: player)
    #expect(choices == PageEngineChoices())
    #expect(try engine("https://www.netflix.com/", choices: choices) == .webKit)
  }

  @Test func addressesWithoutASiteTakeNoChoice() throws {
    let choices = try choices([("about:blank", .webKit), ("file:///video.html", .webKit)])
    #expect(choices == PageEngineChoices())
  }

  // MARK: Plain http

  /// Only Chromium asks before it opens an insecure page.
  @Test(arguments: [
    PageNavigation.openedByShaar, .byPage(in: .chromium), .byPage(in: .webKit),
    .formSubmission(in: .webKit), .popup(openerIn: .webKit),
  ])
  func plainAddressesNeedChromiumWhereSecureOnesAreRequired(_ way: PageNavigation) throws {
    let choices = try choices([("https://video.example/", .webKit)])
    let strict = PageEngineRules(choices: choices, allowsPlainHTTP: false)
    for host in ["www.netflix.com", "video.example"] {
      let plain = try #require(URL(string: "HTTP://\(host)/"))
      let secure = try #require(URL(string: "https://\(host)/"))
      #expect(strict.engine(for: plain, navigation: way) == .chromium)
      #expect(strict.engine(for: secure, navigation: way) == .webKit)
      #expect(PageEngineRules(choices: choices).engine(for: plain, navigation: way) == .webKit)
    }
  }

  // MARK: Navigation

  private let player = URL(string: "https://www.netflix.com/")!
  private let ordinary = URL(string: "https://accounts.example/")!

  @Test func aChromiumPageMovesToAPlayer() {
    let rules = PageEngineRules()
    #expect(rules.engine(for: player, navigation: .byPage(in: .chromium)) == .webKit)
    #expect(rules.engine(for: ordinary, navigation: .byPage(in: .chromium)) == .chromium)
  }

  @Test func aWebKitPageStaysWhileItNavigatesItself() throws {
    let rules = PageEngineRules(choices: try choices([("https://accounts.example/", .chromium)]))
    #expect(rules.engine(for: ordinary, navigation: .byPage(in: .webKit)) == .webKit)
    #expect(rules.engine(for: ordinary, navigation: .openedByShaar) == .chromium)
  }

  @Test func aSubmittedFormStaysWhereItIs() throws {
    let rules = PageEngineRules(choices: try choices([("https://accounts.example/", .webKit)]))
    for url in [player, ordinary] {
      #expect(rules.engine(for: url, navigation: .formSubmission(in: .chromium)) == .chromium)
      #expect(rules.engine(for: url, navigation: .formSubmission(in: .webKit)) == .webKit)
    }
  }

  @Test func aPopupKeepsItsOpenersEngine() throws {
    let blank = try #require(URL(string: "about:blank"))
    for url in [player, ordinary, blank] {
      #expect(
        PageEngineRules().engine(for: url, navigation: .popup(openerIn: .chromium)) == .chromium)
      #expect(PageEngineRules().engine(for: url, navigation: .popup(openerIn: .webKit)) == .webKit)
    }
  }
}
