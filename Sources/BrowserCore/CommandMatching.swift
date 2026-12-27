// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Text helpers shared by typed launcher search and the filter chips, so both match the same
/// fields and show the same domains.
enum CommandText {
  /// The grey secondary text on a row: the host without a leading "www.".
  static func domain(of url: URL?) -> String {
    guard let url else { return "" }
    let host = url.host() ?? url.absoluteString
    if let port = developmentPort(of: url) {
      let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
      return "\(name):\(port)"
    }
    return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  static func developmentPort(of url: URL) -> Int? {
    guard let port = url.port,
      !(port == 80 && url.scheme?.lowercased() == "http"),
      !(port == 443 && url.scheme?.lowercased() == "https"),
      DevelopmentPage.detect(url: url).isDevelopmentPage
    else { return nil }
    return port
  }

  /// True when the URL's site (host without `www.`) starts with the non-empty query.
  static func siteStarts(with query: String, _ url: URL?) -> Bool {
    guard !query.isEmpty, url != nil else { return false }
    return domain(of: url).lowercased().hasPrefix(query.lowercased())
  }

  /// True when the title starts with the non-empty query, ignoring case and accents.
  static func titleStarts(with query: String, _ title: String) -> Bool {
    guard !query.isEmpty else { return false }
    return title.range(
      of: query, options: [.anchored, .caseInsensitive, .diacriticInsensitive], locale: .current)
      != nil
  }

  /// True when both URLs name the same page. See `pageKey` for what is ignored.
  static func sameAddress(_ url: URL?, _ address: URL) -> Bool {
    guard let url else { return false }
    return pageKey(url.absoluteString) == pageKey(address.absoluteString)
  }

  /// Compares pages so "https://site.example" and "https://site.example/" are one page.
  /// Scheme and host case, default ports, a trailing host dot and a root slash are ignored.
  /// The fragment is ignored too: "/doc" and "/doc#intro" are one document, so a typed address
  /// switches to the open tab instead of opening a duplicate.
  static func pageKey(_ address: String) -> String {
    guard var components = URLComponents(string: address) else { return address }
    if let scheme = components.scheme?.lowercased() {
      components.scheme = scheme
      if (scheme == "https" && components.port == 443)
        || (scheme == "http" && components.port == 80)
      {
        components.port = nil
      }
    }
    if let host = components.host?.lowercased() {
      components.host = host.hasSuffix(".") ? String(host.dropLast()) : host
    }
    components.fragment = nil
    if components.path == "/" && components.query == nil { components.path = "" }
    return components.string ?? address
  }

  /// True when the query is empty or any field contains it, ignoring case.
  static func matches(_ query: String, _ field: String) -> Bool {
    query.isEmpty || contains(field, query)
  }

  static func matches(_ query: String, _ fields: (String, String)) -> Bool {
    query.isEmpty || contains(fields.0, query) || contains(fields.1, query)
  }

  static func matches(_ query: String, _ fields: (String, String, String)) -> Bool {
    query.isEmpty || contains(fields.0, query) || contains(fields.1, query)
      || contains(fields.2, query)
  }

  static func matches(_ query: String, _ fields: (String, String, String, String)) -> Bool {
    query.isEmpty || contains(fields.0, query) || contains(fields.1, query)
      || contains(fields.2, query) || contains(fields.3, query)
  }

  /// Many fields are empty, and a localized search is not free even then.
  private static func contains(_ field: String, _ query: String) -> Bool {
    !field.isEmpty && field.localizedStandardContains(query)
  }
}

extension Sequence {
  /// The first `limit` elements that match, asking about each element once. A lazy filter with a
  /// prefix asks again each time the result is counted, indexed or copied.
  func firstMatches(_ limit: Int, where matches: (Element) -> Bool) -> [Element] {
    var found: [Element] = []
    guard limit > 0 else { return found }
    for element in self where matches(element) {
      found.append(element)
      if found.count == limit { break }
    }
    return found
  }
}

/// The searchable fields of each kind of launcher row.
enum CommandFields {
  static func favorite(_ favorite: BrowserFavorite, page: BrowserFavoritePage?) -> (
    String, String, String, String
  ) {
    (
      favorite.title, favorite.originalURL.absoluteString,
      page?.tab.title ?? "", page?.tab.url.absoluteString ?? "",
    )
  }

  static func tab(_ tab: BrowserTab, folderPath: String = "") -> (
    String, String, String, String
  ) {
    (tab.givenName ?? "", tab.title, tab.url.absoluteString, folderPath)
  }

  /// Includes the row's verb so typing "reopen" lists closed tabs.
  static func closedTab(_ entry: ClosedBrowserTab) -> (String, String, String, String) {
    (
      BrowserLocalization.string("Reopen closed tab"), entry.tab.givenName ?? "", entry.tab.title,
      entry.tab.url.absoluteString,
    )
  }

  static func bookmark(_ item: BrowserBookmark) -> (String, String, String) {
    (item.title, item.address ?? "", item.path)
  }

  static func history(_ entry: BrowserHistoryEntry) -> (String, String) {
    (entry.title, entry.address)
  }
}

/// Keeps the best `limit` elements seen so far without sorting the whole input.
struct TopRanked<Element> {
  let limit: Int
  let ranksHigher: (Element, Element) -> Bool
  private(set) var items: [Element] = []

  init(limit: Int, ranksHigher: @escaping (Element, Element) -> Bool) {
    self.limit = limit
    self.ranksHigher = ranksHigher
  }

  /// Whether the element would make the cut; check before doing expensive work on it.
  func admits(_ element: Element) -> Bool {
    guard limit > 0 else { return false }
    guard items.count == limit, let last = items.last else { return true }
    return ranksHigher(element, last)
  }

  mutating func insert(_ element: Element) {
    guard admits(element) else { return }
    let index = items.firstIndex { ranksHigher(element, $0) } ?? items.count
    items.insert(element, at: index)
    if items.count > limit { items.removeLast() }
  }
}
