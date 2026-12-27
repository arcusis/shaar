// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

struct LocalhostMockRule: Codable, Identifiable, Equatable {
  enum Method: String, Codable, CaseIterable {
    case any = "ANY"
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
  }
  enum Fault: String, Codable, CaseIterable {
    case none, networkError, timeout, truncatedBody
  }
  enum Pattern: String, Codable, CaseIterable { case glob, regex }

  var id = UUID()
  var enabled = true
  var urlPattern = "*"
  var pattern = Pattern.glob
  var method = Method.any
  var statusCode = 200
  var latencyMs = 0
  var jitterMs = 0
  var fault = Fault.none
  var headers = ["Content-Type": "application/json"]
  var bodyJSON = "{}"
  let originScope: String

  /// Both matchers use the same anchored glob translation. Regexes are unanchored by default.
  var expression: String {
    guard pattern == .glob else { return urlPattern }
    return "^"
      + urlPattern.components(separatedBy: "*")
      .map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: ".*") + "$"
  }

  var valid: Bool {
    guard !urlPattern.isEmpty, urlPattern.utf8.count <= 2048,
      (200...599).contains(statusCode), (0...120_000).contains(latencyMs),
      (0...120_000).contains(jitterMs), (try? NSRegularExpression(pattern: expression)) != nil
    else { return false }
    return headers.allSatisfy { name, value in
      name.range(of: #"^[A-Za-z0-9!#$%&'*+.^_\x60|~-]+\z"#, options: .regularExpression) != nil
        && value.unicodeScalars.allSatisfy { $0.value == 9 || (32...126).contains($0.value) }
    }
  }

  func matches(url: URL, method: String, origin: String) -> Bool {
    enabled && origin == originScope
      && (self.method == .any || self.method.rawValue == method.uppercased())
      && valid && url.absoluteString.range(of: expression, options: .regularExpression) != nil
  }
}
