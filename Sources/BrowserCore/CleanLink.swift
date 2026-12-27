// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Removes tracking from a link before it is shared, keeping the parameters a page needs.
public enum CleanLink {
  /// Parameters that only identify a campaign, click or recipient, on any site. Keys are lowercase.
  private static let trackingKeys: Set<String> = [
    // Google Ads and Analytics
    "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "gad_source", "gad_campaignid", "_gl", "_ga",
    "srsltid", "gad_adgroupid", "gad_creativeid",
    // Microsoft, Yandex and other ad networks
    "msclkid", "yclid", "ysclid", "_openstat", "twclid", "ttclid", "li_fat_id", "epik", "rdt_cid",
    "s_cid", "s_kwcid", "ef_id", "irclickid", "cjevent", "rb_clickid", "wickedid",
    "irgwc", "sscid", "awc", "itsct", "itscg",
    // Meta
    "fbclid", "mibextid", "fb_action_ids", "fb_action_types", "fb_ref", "fb_source", "__tn__",
    "igsh", "igshid",
    // Email and marketing automation
    "mc_cid", "mc_eid", "_hsenc", "_hsmi", "__hstc", "__hssc", "__hsfp", "hsctatracking",
    "mkt_tok", "_kx", "oly_anon_id", "oly_enc_id", "vero_id", "vero_conv", "_bta_tid", "_bta_c",
    "ml_subscriber", "ml_subscriber_hash", "vgo_ee", "__s", "wt_mc", "wt_zmc",
    "_bhlid", "sfmc_id", "sfmc_activityid",
    // Matomo and Piwik
    "pk_campaign", "pk_kwd", "pk_keyword", "pk_medium", "pk_source", "pk_content", "pk_cid",
    // Referral stamps
    "ref_src", "ref_url",
  ]
  private static let trackingPrefixes = ["utm_", "mtm_", "matomo_", "piwik_", "hsa_", "__cft__"]

  /// Parameters that are tracking only on the pages that add them, and may be page data elsewhere.
  private struct SiteRule {
    let appliesTo: @Sendable (_ host: String, _ path: String) -> Bool
    let keys: Set<String>
    var prefixes: [String] = []

    func isTracking(_ key: String) -> Bool {
      keys.contains(key) || prefixes.contains(where: key.hasPrefix)
    }

    static func domains(_ domains: [String], keys: Set<String>) -> SiteRule {
      SiteRule(appliesTo: { host, _ in isDomain(host, in: domains) }, keys: keys)
    }

    static func hosts(_ hosts: Set<String>, keys: Set<String>) -> SiteRule {
      SiteRule(appliesTo: { host, _ in hosts.contains(host) }, keys: keys)
    }
  }

  private static let siteRules: [SiteRule] = [
    .domains(
      ["youtube.com", "youtu.be"],
      keys: [
        "si", "pp", "feature", "embeds_referring_euri", "embeds_referring_origin", "embeds_euri",
        "source_ve_path",
      ]),
    .domains(["spotify.com"], keys: ["si", "pi", "nd"]),
    .hosts(
      [
        "x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com",
        "mobile.twitter.com",
      ],
      keys: ["s", "t"]),
    .domains(["facebook.com", "fb.com"], keys: ["rdid", "share_url", "sfnsn"]),
    .domains(["threads.com", "threads.net"], keys: ["xmt", "slof"]),
    .domains(["instagram.com"], keys: ["ig_rid", "ig_mid"]),
    .domains(["ebay.com", "etsy.com", "substack.com"], keys: ["r"]),
    .domains(
      ["linkedin.com"],
      keys: [
        "trk", "trkemail", "trackingid", "refid", "lipi", "lici", "midtoken", "midsig", "eid",
        "rcm", "trkinfo",
      ]
    ),
    .hosts(
      ["tiktok.com", "www.tiktok.com", "m.tiktok.com", "vm.tiktok.com", "vt.tiktok.com"],
      keys: [
        "_r", "_t", "sender_device", "sender_web_id", "is_from_webapp", "is_copy_url",
        "share_app_id", "share_link_id", "social_sharing", "source", "u_code", "preview_pb",
        "tt_from", "web_id", "sec_user_id", "checksum", "timestamp", "user_id", "share_author_id",
        "share_scene", "share_item_id", "sharer_language", "ug_btm", "_d", "mid",
        "link_reflow_popup_iteration_sharer",
      ]
    ),
    .domains(["reddit.com"], keys: ["share_id", "rdt", "ref", "ref_source"]),
    .domains(
      ["aliexpress.com", "aliexpress.us"],
      keys: ["spm", "scm", "pvid", "algo_pvid", "algo_exp_id"]),
    SiteRule(
      appliesTo: { host, path in isGoogleDomain(host) && isGoogleMapsPage(host, path: path) },
      keys: ["entry", "g_ep", "g_st"]),
    SiteRule(
      appliesTo: { host, path in isGoogleDomain(host) && path == "/search" },
      keys: [
        "sca_esv", "sxsrf", "ved", "ei", "oq", "gs_lp", "sclient", "iflsig", "uact", "gs_lcrp",
        "rlz", "aqs", "bih", "biw", "dpr",
      ]),
    SiteRule(
      appliesTo: { host, _ in isAmazonRetailDomain(host) },
      keys: [
        "ref", "tag", "psc", "content-id", "crid", "sprefix", "sr", "dib", "dib_tag",
        "linkcode", "linkid", "ascsubtag", "creative", "creativeasin", "camp", "_encoding",
      ],
      prefixes: ["ref_", "pd_rd_", "pf_rd_"]),
  ]

  private static let retailHostPrefixes: Set<String> = ["www", "smile", "m", "a"]
  private static let maxRedirectDepth = 3

  public static func clean(_ url: URL) -> URL {
    // A copied web address may include credentials. Never accept them from a redirect.
    guard url.user != nil || url.password != nil else { return clean(url, depth: 0) }
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return url
    }
    components.user = nil
    components.password = nil
    guard let sanitized = components.url, NavigationInput.isWebURL(sanitized) else { return url }
    return clean(sanitized, depth: 0)
  }

  private static func clean(_ url: URL, depth: Int) -> URL {
    guard NavigationInput.isWebURL(url), let host = SiteSettingKey.site(for: url),
      var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return url }
    if depth < maxRedirectDepth, let destination = redirectDestination(components, host: host) {
      return clean(destination, depth: depth + 1)
    }
    let hasEmptyQuery = components.percentEncodedQuery == ""
    let pagePath = components.path
    // Decode only the key for matching. Re-encoding values can turn %2B into a literal +.
    let items = components.percentEncodedQueryItems
    let kept = items?.filter {
      !isTracking(
        ($0.name.removingPercentEncoding ?? $0.name).lowercased(), host: host, path: pagePath)
    }
    let path = components.percentEncodedPath
    let cleanedPath = isAmazonRetailDomain(host) ? pathWithoutAmazonReferral(path) : path
    if kept?.count == items?.count && cleanedPath == path && !hasEmptyQuery {
      return url
    }
    if hasEmptyQuery || kept?.count != items?.count {
      components.percentEncodedQueryItems = kept?.isEmpty == true ? nil : kept
    }
    if cleanedPath != path { components.percentEncodedPath = cleanedPath }
    return components.url ?? url
  }

  private static func isTracking(_ key: String, host: String, path: String) -> Bool {
    if trackingKeys.contains(key) || trackingPrefixes.contains(where: key.hasPrefix) {
      return true
    }
    return siteRules.contains { $0.appliesTo(host, path) && $0.isTracking(key) }
  }

  /// Amazon appends `/ref=…` segments that only identify the click source.
  private static func pathWithoutAmazonReferral(_ path: String) -> String {
    let segments = path.split(separator: "/", omittingEmptySubsequences: false)
      .filter { String($0).removingPercentEncoding?.lowercased().hasPrefix("ref=") != true }
    return segments.joined(separator: "/")
  }

  private static func redirectDestination(_ components: URLComponents, host: String) -> URL? {
    let keys: Set<String>
    switch (host, components.percentEncodedPath) {
    case (_, "/url") where isGoogleDomain(host):
      // Google can send both parameters with one empty.
      keys = ["q", "url"]
    case ("l.facebook.com", "/l.php"), ("lm.facebook.com", "/l.php"), ("l.instagram.com", "/"):
      keys = ["u"]
    case ("youtube.com", "/redirect"), ("www.youtube.com", "/redirect"):
      keys = ["q"]
    case (_, "/") where host.hasSuffix(".safelinks.protection.outlook.com"):
      keys = ["url"]
    case ("duckduckgo.com", "/l/"):
      keys = ["uddg"]
    default:
      return nil
    }
    return components.queryItems?.lazy
      .filter { keys.contains($0.name.lowercased()) }
      .compactMap { $0.value.flatMap(URL.init(string:)) }
      .first(where: NavigationInput.isWebURL)
  }

  private static func isGoogleDomain(_ host: String) -> Bool {
    let labels = host.split(separator: ".")
    guard let last = labels.last, labels.count >= 2 else { return false }
    let previous = labels[labels.count - 2]
    if previous == "google" { return last == "com" || last.count == 2 }
    return labels.count >= 3 && labels[labels.count - 3] == "google"
      && (previous == "co" || previous == "com") && last.count == 2
  }

  private static func isGoogleMapsPage(_ host: String, path: String) -> Bool {
    host.hasPrefix("maps.") || path == "/maps" || path.hasPrefix("/maps/")
  }

  /// Amazon's storefronts, not its other subdomains such as `aws.amazon.com`.
  private static func isAmazonRetailDomain(_ host: String) -> Bool {
    let labels = host.split(separator: ".")
    guard let amazon = labels.lastIndex(of: "amazon") else { return false }
    let prefix = labels[..<amazon]
    guard prefix.isEmpty || (prefix.count == 1 && retailHostPrefixes.contains(String(prefix[0])))
    else { return false }
    let suffix = Array(labels[(amazon + 1)...])
    if suffix.count == 1 { return suffix[0] == "com" || suffix[0].count == 2 }
    return suffix.count == 2 && ["co", "com"].contains(suffix[0]) && suffix[1].count == 2
  }

  private static func isDomain(_ host: String, in domains: [String]) -> Bool {
    domains.contains { host == $0 || host.hasSuffix(".\($0)") }
  }
}
