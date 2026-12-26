// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

enum BrowserServiceRequest: Equatable {
  case open(URL)
  case search(String)

  @MainActor
  static func openURL(from pasteboard: NSPasteboard) -> Self? {
    guard let item = singleItem(in: pasteboard),
      let text = item.string(forType: .URL) ?? item.string(forType: .string),
      text.utf8.count <= IncomingURLPolicy.maximumLength
    else { return nil }
    let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !address.contains(where: \.isWhitespace), !address.contains("\\"),
      !address.unicodeScalars.contains(where: isUnsafe),
      let url = IncomingURLPolicy.url(from: address),
      let separator = address.range(of: "://")
    else { return nil }
    // Foundation can report a nil port for both an omitted port and an overflowing one.
    // Refuse encoded authority delimiters while still allowing escapes in paths and queries.
    let authority = address[separator.upperBound...].prefix { !"/?#".contains($0) }
    guard !authority.contains("%"),
      url.port != nil || !authority.contains(":") || authority.hasSuffix("]")
    else { return nil }
    return .open(url)
  }

  @MainActor
  static func searchText(from pasteboard: NSPasteboard) -> Self? {
    guard let text = singleItem(in: pasteboard)?.string(forType: .string),
      text.utf8.count <= 4096
    else { return nil }
    let query = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !query.isEmpty, !query.unicodeScalars.contains(where: isUnsafe) else { return nil }
    return .search(query)
  }

  @MainActor
  private static func singleItem(in pasteboard: NSPasteboard) -> NSPasteboardItem? {
    guard let items = pasteboard.pasteboardItems, items.count == 1,
      let item = items.first, !item.types.contains(.fileURL)
    else { return nil }
    return item
  }

  private static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.generalCategory == .control || scalar.properties.isBidiControl
  }

  func destination(using engine: BrowserSearchEngine) -> URL? {
    switch self {
    case .open(let url): return url
    case .search(let query):
      // Even text that looks like an address must stay a query on the selected engine.
      let endpoint = engine.searchEndpoint
      var components = URLComponents(string: endpoint.url)
      components?.queryItems = [URLQueryItem(name: endpoint.queryName, value: query)]
      let encoded = components?.percentEncodedQuery
      components?.percentEncodedQuery = encoded?.replacingOccurrences(of: "+", with: "%2B")
      return components?.url
    }
  }
}

@MainActor
final class BrowserServicesProvider: NSObject {
  private let receive: (BrowserServiceRequest) -> Bool

  init(receive: @escaping (BrowserServiceRequest) -> Bool) {
    self.receive = receive
  }

  @objc(openURLInShaar:userData:error:)
  func openURLInShaar(
    _ pasteboard: NSPasteboard, userData: String?,
    error: AutoreleasingUnsafeMutablePointer<NSString?>?
  ) {
    guard let request = BrowserServiceRequest.openURL(from: pasteboard) else {
      error?.pointee = ShellL10n.string("Select a single HTTP or HTTPS URL.") as NSString
      return
    }
    deliver(request, error: error)
  }

  @objc(searchWithShaar:userData:error:)
  func searchWithShaar(
    _ pasteboard: NSPasteboard, userData: String?,
    error: AutoreleasingUnsafeMutablePointer<NSString?>?
  ) {
    guard let request = BrowserServiceRequest.searchText(from: pasteboard) else {
      error?.pointee = ShellL10n.string("Select a short passage of text to search for.") as NSString
      return
    }
    deliver(request, error: error)
  }

  private func deliver(
    _ request: BrowserServiceRequest, error: AutoreleasingUnsafeMutablePointer<NSString?>?
  ) {
    if !receive(request) {
      error?.pointee = ShellL10n.string("Shaar could not open a browser window.") as NSString
    }
  }
}
