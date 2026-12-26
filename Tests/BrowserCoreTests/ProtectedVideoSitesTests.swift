// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Suite struct ProtectedVideoSitesTests {
  @Test func emptyHostAfterStrippingWWWHasNoSiteOrChoice() throws {
    let url = try #require(URL(string: "https://www../"))
    #expect(ProtectedVideoSites.host(of: url) == nil)
    #expect(ProtectedVideoSites.site(for: url) == nil)
    var choices = PageEngineChoices()
    choices.choose(.webKit, for: url)
    #expect(choices.sites.isEmpty)
  }

  @Test(arguments: [
    "amazon.nl", "amazon.pl", "amazon.se", "amazon.sg", "amazon.ae", "amazon.sa",
    "amazon.com.tr", "amazon.com.be",
  ])
  func storefrontsRouteOnlyVideoAndMusic(_ store: String) throws {
    for path in ["/GP/Video", "/-/fr/GP/video/detail/1", "/-/en-US/gp/VIDEO/", "/-/nl_BE/gp/video"]
    {
      let url = try #require(URL(string: "https://www.\(store)\(path)"))
      #expect(ProtectedVideoSites.service(for: url)?.site == "primevideo.com")
    }
    let music = try #require(URL(string: "https://music.\(store)/"))
    #expect(ProtectedVideoSites.service(for: music)?.site == "music.amazon.com")
    let retail = try #require(URL(string: "https://www.\(store)/-/fr/dp/1"))
    #expect(PageEngineRules().engine(for: retail) == .chromium)
  }

  @Test(arguments: [
    "tv.youtube.com", "plus.espn.com", "discoveryplus.com", "fubo.tv", "watch.sling.com",
    "stream.directv.com", "starz.com", "mgmplus.com", "amcplus.com", "britbox.com", "mubi.com",
    "criterionchannel.com", "f1tv.formula1.com", "play.qobuz.com",
  ])
  func dedicatedPlayerHostsUseWebKit(_ host: String) throws {
    let url = try #require(URL(string: "https://\(host)/"))
    #expect(ProtectedVideoSites.service(for: url)?.site == host)
    #expect(PageEngineRules().engine(for: url) == .webKit)
    let login = try #require(URL(string: "https://login.\(host)/"))
    #expect(PageEngineRules().engine(for: login) == .chromium)
  }

  @Test(arguments: [
    ("www.jiohotstar.com/in", "hotstar.com"),
    ("classical.music.apple.com/us", "music.apple.com"),
    ("espn.com/watch", "plus.espn.com"),
    ("www.espn.com./WaTcH/player?id=1", "plus.espn.com"),
    ("www.amazon.com/-/es/gp/video", "primevideo.com"),
  ])
  func playerAliasesShareEngineChoices(_ address: String, _ site: String) throws {
    let url = try #require(URL(string: "https://\(address)"))
    #expect(PageEngineRules().engine(for: url) == .webKit)
    var choices = PageEngineChoices()
    choices.choose(.chromium, for: url)
    #expect(choices.sites == [site])
    let main = try #require(URL(string: "https://\(site)/"))
    #expect(PageEngineRules(choices: choices).engine(for: main) == .chromium)
  }

  @Test(arguments: [
    "amazon.de/-//gp/video", "amazon.de/-/de/gp/videogames", "amazon.de/-/de/gp/video/../cart",
    "amazon.com/-/en%2Fus/gp/video", "amazon.com/-/en/gp%2Fvideo", "amazon.com/-/en/us/gp/video",
    "espn.com/", "espn.com/news", "espn.com/login", "espn.com/watchlist", "espn.com/-/en/watch",
    "espn.com/watch/../news", "espn.com/watch%2Fplayer", "espn.com:8443/watch",
    "news.espn.com/watch",
    "www.youtube.com/watch?v=1", "sling.com/", "directv.com/", "formula1.com/", "qobuz.com/",
    "play.qobuz.com.example/", "accounts.apple.com/", "login.jiohotstar.com/",
  ])
  func unrelatedPagesStayInChromium(_ address: String) throws {
    let url = try #require(URL(string: "https://\(address)"))
    #expect(ProtectedVideoSites.service(for: url) == nil)
    #expect(PageEngineRules().engine(for: url) == .chromium)
  }
}
