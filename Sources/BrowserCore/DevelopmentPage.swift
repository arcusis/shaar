// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

public enum DevelopmentFramework: String, CaseIterable, Sendable {
  case nextJS = "Next.js"
  case vite = "Vite"
  case angular = "Angular"
  case nuxt = "Nuxt"
  case remix = "Remix / React Router"
  case astro = "Astro"
  case svelteKit = "SvelteKit"
}

public struct DevelopmentPageMarkers: Sendable {
  public var responseHeaders: [String: String]
  public var resourcePaths: [String]
  public var documentMarkers: [String]

  public init(
    responseHeaders: [String: String] = [:], resourcePaths: [String] = [],
    documentMarkers: [String] = []
  ) {
    self.responseHeaders = responseHeaders
    self.resourcePaths = resourcePaths
    self.documentMarkers = documentMarkers
  }
}

enum LocalHost {
  /// Returns the lowercased bare host from an authority string (`host`, `host:port`, `[::1]`, or
  /// `[::1]:8000`).
  static func bareHost(fromAuthority authority: String) -> String {
    let lowered = authority.lowercased()
    if lowered.hasPrefix("["), let closing = lowered.firstIndex(of: "]") {
      let after = lowered.index(after: closing)
      if after == lowered.endIndex || lowered[after] == ":" {
        return String(lowered[lowered.index(after: lowered.startIndex)..<closing])
      }
    }
    return String(lowered.prefix { $0 != ":" })
  }

  /// True when a lowercased bare host has `suffix` with a non-empty label before it.
  static func hasDomainSuffix(_ host: String, suffix: String) -> Bool {
    host.count > suffix.count && host.hasSuffix(suffix)
  }

  /// Parses an IPv4 dotted-quad into its four octets.
  static func ipv4Octets(_ host: String) -> [UInt8]? {
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var octets: [UInt8] = []
    octets.reserveCapacity(4)
    for part in parts {
      guard let octet = UInt8(part) else { return nil }
      octets.append(octet)
    }
    return octets
  }

  /// True for loopback, unspecified local bind addresses, and local-only dev suffixes that default
  /// to HTTP when typed without a scheme.
  static func isLocalHost(_ host: String) -> Bool {
    if host == "localhost"
      || hasDomainSuffix(host, suffix: ".localhost")
      || hasDomainSuffix(host, suffix: ".local")
      || hasDomainSuffix(host, suffix: ".test")
      || host == "::1" || host == "::" || host == "0.0.0.0"
    {
      return true
    }
    guard let octets = ipv4Octets(host) else { return false }
    return octets[0] == 127
  }
}

public struct DevelopmentPage: Sendable {
  public let isDevelopmentPage: Bool
  public let detectedFramework: DevelopmentFramework?
  public let port: Int?

  /// The hosts that are always local, as Settings shows them. `isLocalDevelopmentURL` decides.
  public static let localHosts = ["localhost", "*.localhost", "*.test", "127.0.0.1", "[::1]"]

  /// The ports of the usual development servers. On them private addresses of the network are local.
  public static let localNetworkPorts = [
    3000, 3001, 3333, 4000, 4173, 4200, 4321, 5000, 5173, 5174, 6006, 8000, 8080, 8081, 8787,
    8888, 54321,
  ]

  public static func detect(url: URL, markers: DevelopmentPageMarkers = .init()) -> Self {
    guard isLocalDevelopmentURL(url) else {
      return Self(isDevelopmentPage: false, detectedFramework: nil, port: nil)
    }
    return Self(
      isDevelopmentPage: true, detectedFramework: detectFramework(markers), port: url.port)
  }

  private static let commonDevelopmentPorts: Set<Int> = Set(localNetworkPorts)

  private static func isLocalDevelopmentURL(_ url: URL) -> Bool {
    guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
      let host = url.host()?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
      !host.isEmpty
    else { return false }
    if LocalHost.isLocalHost(host) || LocalHost.hasDomainSuffix(host, suffix: ".ts.net") {
      return true
    }
    guard let octets = LocalHost.ipv4Octets(host),
      let port = url.port, commonDevelopmentPorts.contains(port)
    else { return false }
    if octets[0] == 10 || (octets[0] == 192 && octets[1] == 168) { return true }
    if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
    return octets[0] == 100 && (64...127).contains(octets[1])
  }

  private static func detectFramework(_ markers: DevelopmentPageMarkers) -> DevelopmentFramework? {
    let headers = markers.responseHeaders.map { "\($0.key.lowercased()):\($0.value.lowercased())" }
    let resources = markers.resourcePaths.map { $0.lowercased() }
    let document = markers.documentMarkers.map { $0.lowercased() }
    func has(_ token: String, in values: [String]) -> Bool {
      values.contains { $0.contains(token) }
    }
    if has("next.js", in: headers) || has("/_next/", in: resources)
      || has("__next", in: document) || has("__next_f", in: document)
    {
      return .nextJS
    }
    if has("ng-version", in: document) || has("angular", in: headers) { return .angular }
    if has("/_nuxt/", in: resources) || has("__nuxt", in: document) { return .nuxt }
    if has("__remix", in: document) || has("react-router", in: document) { return .remix }
    if has("astro-island", in: document) || has("astro", in: headers) { return .astro }
    if has("_app/immutable", in: resources) || has("sveltekit", in: document) { return .svelteKit }
    if has("/@vite/client", in: resources) || has("vite", in: headers) { return .vite }
    return nil
  }
}
