// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// One project, anchored at a development origin. Never persist a path or credentials.
struct LocalhostEnvironmentGroup: Codable, Equatable, Sendable {
  enum Label: String, Codable, CaseIterable { case local, preview, staging, prod }

  let local: String
  private var destinations: [Label: String] = [:]

  init?(localURL: URL) {
    guard DevelopmentPage.detect(url: localURL).isDevelopmentPage,
      NavigationInput.isWebURL(localURL), let origin = SiteOrigin.string(for: localURL)
    else { return nil }
    local = origin
  }

  subscript(label: Label) -> String? {
    label == .local ? local : destinations[label]
  }

  func contains(_ origin: String) -> Bool {
    local == origin || destinations.values.contains(origin)
  }

  mutating func set(_ value: String, for label: Label) -> Bool {
    guard label != .local else { return false }
    let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if input.isEmpty {
      destinations[label] = nil
      return true
    }
    guard let url = URL(string: input), let origin = Self.validOrigin(url),
      !Label.allCases.contains(where: { $0 != label && self[$0] == origin })
    else { return false }
    destinations[label] = origin
    return true
  }

  private static func validOrigin(_ url: URL) -> String? {
    guard NavigationInput.isWebURL(url), url.path().isEmpty || url.path() == "/",
      url.query() == nil, url.fragment() == nil
    else { return nil }
    return SiteOrigin.string(for: url)
  }

  static func switchOrigin(of page: URL, to destination: URL) -> URL? {
    guard NavigationInput.isWebURL(page), let origin = validOrigin(destination),
      var result = URLComponents(string: origin),
      let source = URLComponents(url: page, resolvingAgainstBaseURL: false)
    else { return nil }
    result.percentEncodedPath = source.percentEncodedPath
    result.percentEncodedQuery = source.percentEncodedQuery
    result.percentEncodedFragment = source.percentEncodedFragment
    return result.url
  }
}
