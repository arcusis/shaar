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
    "srsltid",
    // Microsoft, Yandex and other ad networks
    "msclkid", "yclid", "ysclid", "_openstat", "twclid", "ttclid", "li_fat_id", "epik", "rdt_cid",
    "s_cid", "s_kwcid", "ef_id", "irclickid", "cjevent", "rb_clickid", "wickedid",
    // Meta
    "fbclid", "mibextid", "fb_action_ids", "fb_action_types", "fb_ref", "fb_source", "__tn__",
    "igsh", "igshid",
    // Email and marketing automation
    "mc_cid", "mc_eid", "_hsenc", "_hsmi", "__hstc", "__hssc", "__hsfp", "hsctatracking",
    "mkt_tok", "_kx", "oly_anon_id", "oly_enc_id", "vero_id", "vero_conv", "_bta_tid", "_bta_c",
    "ml_subscriber", "ml_subscriber_hash", "vgo_ee", "__s", "wt_mc", "wt_zmc",
    // Matomo and Piwik
    "pk_campaign", "pk_kwd", "pk_keyword", "pk_medium", "pk_source", "pk_content", "pk_cid",
    // Referral stamps
    "ref_src", "ref_url",
  ]
  private static let trackingPrefixes = ["utm_", "mtm_", "matomo_", "piwik_", "hsa_", "__cft__"]

  /// Parameters that are tracking only on the sites that add them, and may be page data elsewhere.
  private static let siteTrackingKeys: [(domains: [String], keys: Set<String>)] = [
    (["youtube.com", "youtu.be"], ["si", "pp", "feature"]),
    (["spotify.com"], ["si", "nd"]),
    (["x.com", "twitter.com"], ["s", "t"]),
    (["instagram.com"], ["img_index"]),
    (
      ["linkedin.com"],
      ["trk", "trkemail", "trackingid", "refid", "lipi", "lici", "midtoken", "midsig", "eid"]
    ),
    (
      ["tiktok.com"],
      [
        "_r", "_t", "sender_device", "sender_web_id", "is_from_webapp", "is_copy_url",
        "share_app_id", "share_link_id", "social_sharing", "source", "u_code", "preview_pb",
        "tt_from",
      ]
    ),
    (["reddit.com"], ["share_id", "rdt"]),
    (["aliexpress.com", "aliexpress.us"], ["spm", "scm", "pvid", "algo_pvid", "algo_exp_id"]),
  ]

  private static let amazonTrackingKeys: Set<String> = [
    "ref", "tag", "psc", "content-id", "crid", "sprefix", "sr", "dib", "dib_tag",
    "linkcode", "linkid", "ascsubtag", "creative", "creativeasin", "camp", "_encoding",
  ]
  private static let amazonTrackingPrefixes = ["ref_", "pd_rd_", "pf_rd_"]

  private static let maxRedirectDepth = 3

  public static func clean(_ url: URL) -> URL {
    clean(url, depth: 0)
  }

  private static func clean(_ url: URL, depth: Int) -> URL {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return url
    }
    if depth < maxRedirectDepth, let destination = googleRedirectDestination(components) {
      return clean(destination, depth: depth + 1)
    }
    let hasCredentials = components.user != nil || components.password != nil
    let hasEmptyQuery = components.percentEncodedQuery == ""
    let host = components.host?.lowercased() ?? ""
    // Decode only the key for matching. Re-encoding values can turn %2B into a literal +.
    let items = components.percentEncodedQueryItems
    let kept = items?.filter {
      !isTracking(($0.name.removingPercentEncoding ?? $0.name).lowercased(), host: host)
    }
    let path = components.percentEncodedPath
    let cleanedPath = isAmazonDomain(host) ? pathWithoutAmazonReferral(path) : path
    if kept?.count == items?.count && cleanedPath == path
      && !hasCredentials && !hasEmptyQuery
    {
      return url
    }
    components.user = nil
    components.password = nil
    if hasEmptyQuery || kept?.count != items?.count {
      components.percentEncodedQueryItems = kept?.isEmpty == true ? nil : kept
    }
    if cleanedPath != path { components.percentEncodedPath = cleanedPath }
    return components.url ?? url
  }

  private static func isTracking(_ key: String, host: String) -> Bool {
    if trackingKeys.contains(key) || trackingPrefixes.contains(where: key.hasPrefix) {
      return true
    }
    let siteRule = siteTrackingKeys.first { isDomain(host, in: $0.domains) }
    if siteRule?.keys.contains(key) == true { return true }
    if isAmazonDomain(host) {
      return amazonTrackingKeys.contains(key)
        || amazonTrackingPrefixes.contains(where: key.hasPrefix)
    }
    return false
  }

  /// Amazon appends `/ref=…` segments that only identify the click source.
  private static func pathWithoutAmazonReferral(_ path: String) -> String {
    let segments = path.split(separator: "/", omittingEmptySubsequences: false)
      .filter { String($0).removingPercentEncoding?.lowercased().hasPrefix("ref=") != true }
    return segments.joined(separator: "/")
  }

  private static func googleRedirectDestination(_ components: URLComponents) -> URL? {
    guard isGoogleDomain(components.host?.lowercased() ?? ""),
      components.path == "/url",
      let value = components.queryItems?.first(where: {
        ["q", "url"].contains($0.name.lowercased())
      })?.value,
      let destination = URL(string: value),
      NavigationInput.isWebURL(destination)
    else { return nil }
    return destination
  }

  private static func isGoogleDomain(_ host: String) -> Bool {
    let labels = host.split(separator: ".")
    guard let last = labels.last, labels.count >= 2 else { return false }
    let previous = labels[labels.count - 2]
    if previous == "google" { return last == "com" || last.count == 2 }
    return labels.count >= 3 && labels[labels.count - 3] == "google"
      && (previous == "co" || previous == "com") && last.count == 2
  }

  private static func isAmazonDomain(_ host: String) -> Bool {
    let labels = host.split(separator: ".")
    guard let amazon = labels.lastIndex(of: "amazon") else { return false }
    let suffix = Array(labels[(amazon + 1)...])
    if suffix.count == 1 { return suffix[0] == "com" || suffix[0].count == 2 }
    return suffix.count == 2 && ["co", "com"].contains(suffix[0]) && suffix[1].count == 2
  }

  private static func isDomain(_ host: String, in domains: [String]) -> Bool {
    domains.contains { host == $0 || host.hasSuffix(".\($0)") }
  }
}
