// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

enum InspectorNetworkFormatter {
  typealias Request = InspectorPageToolsModel.RequestRow
  static let bodyLimit = 1_048_576

  static func isAPIRequest(_ row: Request) -> Bool {
    let kind = row.kind.lowercased()
    let path = URL(string: row.url)?.pathComponents.map { $0.lowercased() } ?? []
    return ["fetch", "xhr", "xmlhttprequest"].contains(kind) || kind.contains("json")
      || path.contains("api") || path.contains("graphql")
  }

  static func isSlow(_ row: Request) -> Bool { (row.duration ?? 0) >= 500 }

  static func prettyJSON(_ raw: String) -> String {
    guard raw.utf8.count <= bodyLimit,
      let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)),
      let data = try? JSONSerialization.data(
        withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
      data.count <= bodyLimit
    else { return raw }
    return String(decoding: data, as: UTF8.self)
  }

  static func isLocalhost(_ url: URL) -> Bool {
    guard let host = url.host()?.lowercased(), ["http", "https"].contains(url.scheme?.lowercased())
    else { return false }
    return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host) || host.hasSuffix(".localhost")
  }

  static func canReplay(_ row: Request, origin: String?) -> Bool {
    guard let origin, let url = URL(string: row.url), let destination = SiteOrigin.string(for: url),
      url.user == nil, url.password == nil, !row.url.contains("\\"),
      ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"].contains(row.method)
    else { return false }
    return destination == origin || isLocalhost(url)
  }

  // Only content negotiation metadata may leave the Inspector. Custom headers can carry
  // credentials even when Chromium hasn't masked them. Never forward redaction placeholders.
  private static func publicHeaders(_ row: Request) -> [[String]] {
    row.headers.compactMap { header in
      guard let name = header["name"], let value = header["value"],
        ["accept", "content-type", "accept-language"].contains(name.lowercased()),
        value.rangeOfCharacter(from: .controlCharacters) == nil, value != "[redacted]"
      else { return nil }
      return [name, value]
    }
  }

  private static func quoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  static func curl(_ row: Request) -> String {
    let headers = publicHeaders(row).map { "-H " + quoted($0.joined(separator: ": ")) }
    return (["curl --globoff -X", quoted(row.method)] + headers + ["--", quoted(row.url)])
      .joined(separator: " ")
  }

  static func literal(_ value: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return (try? String(decoding: encoder.encode(value), as: UTF8.self)) ?? "null"
  }

  static func fetch(_ row: Request) -> String {
    let headers = publicHeaders(row).map { "[\(literal($0[0])), \(literal($0[1]))]" }
      .joined(separator: ", ")
    return
      "fetch(\(literal(row.url)), {method: \(literal(row.method)), headers: [\(headers)], redirect: 'error'})"
  }
}
