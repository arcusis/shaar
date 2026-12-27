// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// One streaming service and the addresses of its web player.
///
/// Hosts match exactly, apart from a leading `www.`. A service's other hosts stay out on purpose:
/// other sites sign people in through them, and those pages must finish where they started.
public struct ProtectedVideoService: Equatable, Sendable {
  /// A host with a player. `path` limits it to one part of the site, such as a film section.
  struct Player: Equatable, Sendable {
    let host: String
    var path: String?
  }

  /// The service's main host. A choice the user makes for the service is kept under it.
  public let site: String
  let players: [Player]

  init(_ site: String, alsoAt players: [Player] = []) {
    self.site = site
    self.players = [Player(host: site)] + players
  }

  func plays(host: String, path: String) -> Bool {
    players.contains { player in
      guard player.host == host else { return false }
      guard let section = player.path else { return true }
      var path = path.lowercased()[...]
      // Amazon storefronts can prefix the video section with a language and region.
      if section == "/gp/video",
        let locale = path.prefixMatch(of: #/^/-/[a-z]{2,3}(?:[-_][a-z]{2})?(?=/)/#)
      {
        path = path[locale.range.upperBound...]
      }
      return path == section || path.hasPrefix(section + "/")
    }
  }
}

/// The streaming services whose protected video needs WebKit.
public enum ProtectedVideoSites {
  private static let stores = [
    "amazon.com", "amazon.ca", "amazon.co.jp", "amazon.co.uk", "amazon.com.au", "amazon.com.br",
    "amazon.com.mx", "amazon.de", "amazon.es", "amazon.fr", "amazon.in", "amazon.it",
    "amazon.nl", "amazon.pl", "amazon.se", "amazon.sg", "amazon.ae", "amazon.sa",
    "amazon.com.tr", "amazon.com.be",
  ]

  static let services = [
    ProtectedVideoService("netflix.com"),
    ProtectedVideoService("disneyplus.com"),
    ProtectedVideoService(
      "primevideo.com", alsoAt: stores.map { .init(host: $0, path: "/gp/video") }),
    ProtectedVideoService(
      "hbomax.com",
      alsoAt: [.init(host: "play.hbomax.com"), .init(host: "max.com"), .init(host: "play.max.com")]),
    ProtectedVideoService("hulu.com"),
    ProtectedVideoService("paramountplus.com"),
    ProtectedVideoService("peacocktv.com"),
    ProtectedVideoService("crunchyroll.com"),
    ProtectedVideoService("tv.apple.com"),
    ProtectedVideoService("music.apple.com", alsoAt: [.init(host: "classical.music.apple.com")]),
    ProtectedVideoService("open.spotify.com"),
    ProtectedVideoService("listen.tidal.com"),
    ProtectedVideoService("deezer.com"),
    ProtectedVideoService(
      "music.amazon.com",
      alsoAt: stores.dropFirst().map { .init(host: "music." + $0) }),
    // Untested: they use protected video, but nobody has reported playback in an app like Shaar.
    ProtectedVideoService("dazn.com"),
    ProtectedVideoService("hotstar.com", alsoAt: [.init(host: "jiohotstar.com")]),
    ProtectedVideoService("rakuten.tv"),
    ProtectedVideoService("skyshowtime.com"),
    ProtectedVideoService("nowtv.com"),
    ProtectedVideoService("tv.youtube.com"),
    ProtectedVideoService("plus.espn.com", alsoAt: [.init(host: "espn.com", path: "/watch")]),
    ProtectedVideoService("discoveryplus.com"),
    ProtectedVideoService("fubo.tv"),
    ProtectedVideoService("watch.sling.com"),
    ProtectedVideoService("stream.directv.com"),
    ProtectedVideoService("starz.com"),
    ProtectedVideoService("mgmplus.com"),
    ProtectedVideoService("amcplus.com"),
    ProtectedVideoService("britbox.com"),
    ProtectedVideoService("mubi.com"),
    ProtectedVideoService("criterionchannel.com"),
    ProtectedVideoService("f1tv.formula1.com"),
    ProtectedVideoService("play.qobuz.com"),
  ]

  /// The service whose player is at this address, if any.
  public static func service(for url: URL) -> ProtectedVideoService? {
    guard usesDefaultPort(url), let host = host(of: url) else { return nil }
    let path = url.standardized.path(percentEncoded: true)
    return services.first { $0.plays(host: host, path: path) }
  }

  /// The name a choice for this page is kept under: its service, or its own site.
  public static func site(for url: URL) -> String? { service(for: url)?.site ?? host(of: url) }

  /// The companies whose pages can take part in one sign-in with this page: its own, and every
  /// one with a player of its service.
  static func companies(for url: URL) -> Set<String> {
    let hosts = (service(for: url)?.players.map(\.host) ?? []) + [host(of: url)].compactMap { $0 }
    return Set(hosts.map(company(ofHost:)))
  }

  /// The end of a host that a company's pages share, such as `spotify.com` or `amazon.co.uk`.
  /// An unusual ending gives too short a name, which only keeps more pages in Chromium.
  private static func company(ofHost host: String) -> String {
    let labels = host.split(separator: ".")
    let endsInCountry =
      labels.count > 2 && labels[labels.count - 1].count == 2
      && ["co", "com", "org", "net"].contains(labels[labels.count - 2])
    return labels.suffix(endsInCountry ? 3 : 2).joined(separator: ".")
  }

  /// The page's site without a leading `www.`, or nil for an address that is not a web page.
  static func host(of url: URL) -> String? {
    guard let site = SiteSettingKey.site(for: url) else { return nil }
    let host = site.hasPrefix("www.") ? String(site.dropFirst(4)) : site
    return host.isEmpty ? nil : host
  }

  private static func usesDefaultPort(_ url: URL) -> Bool {
    guard let port = url.port else { return true }
    return port == (url.scheme?.lowercased() == "https" ? 443 : 80)
  }
}
