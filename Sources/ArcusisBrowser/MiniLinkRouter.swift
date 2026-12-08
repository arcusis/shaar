// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// Chooses the best Space destination for an external link (CLI auth, MCP OAuth,
/// or links clicked in other apps) using account hints, remembered switches, and
/// existing Space/Profile ownership before falling back to the last active Space.
enum MiniLinkRouter {
  private static let consumerEmailDomains: Set<String> = [
    "gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com",
    "icloud.com", "me.com", "mac.com", "yahoo.com", "proton.me", "protonmail.com",
  ]

  private static let genericAuthHosts: Set<String> = [
    "accounts.google.com", "login.microsoftonline.com", "login.live.com",
    "appleid.apple.com", "idmsa.apple.com", "auth0.com",
  ]

  private static let localHosts: Set<String> = [
    "localhost", "127.0.0.1", "::1", "[::1]", "0.0.0.0",
  ]

  private static let genericMicrosoftTenants: Set<String> = [
    "common", "organizations", "consumers", "oauth2", "v2.0",
  ]

  static func resolveDestination(
    for url: URL,
    session: BrowserSession,
    accountsByProfile: [UUID: [ConnectedAccount]],
    rememberedHosts: [String: UUID] = [:]
  ) -> UUID? {
    let hints = extractHints(from: url)

    // 1. Exact account email hint (login_hint, email, etc.).
    for email in hints.emails {
      if let spaceID = uniqueSpace(
        matchingEmail: email, session: session, accountsByProfile: accountsByProfile)
      {
        return spaceID
      }
    }

    // 2. Workspace / organization domain hint (hd, domain_hint, Microsoft tenant, or non-consumer email domain).
    for domain in hints.domains {
      if let spaceID = uniqueSpace(
        matchingDomain: domain, session: session, accountsByProfile: accountsByProfile)
      {
        return spaceID
      }
    }

    // 3. Remembered manual profile switch for this routing host.
    if let host = routingHost(for: url),
      let remembered = rememberedHosts[host],
      session.spaces.contains(where: { $0.id == remembered })
    {
      return remembered
    }

    // 4. Unique Space/Profile ownership in favorites, pinned/open tabs, or folders.
    for host in hints.candidateHosts {
      if let spaceID = uniqueSpace(owningHost: host, session: session) {
        return spaceID
      }
    }

    // 5. Fallback to the last active Space.
    return nil
  }

  /// Canonical host key used for remembering a user's manual Mini-window Space choice.
  static func routingHost(for url: URL) -> String? {
    let hints = extractHints(from: url)
    if let target = hints.embeddedHosts.first(where: { !isLocalHost($0) && !isGenericAuthHost($0) })
    {
      return target
    }
    if let host = normalizedHost(url), !isLocalHost(host) {
      return host
    }
    return nil
  }

  private struct URLHints {
    var emails: [String] = []
    var domains: [String] = []
    var embeddedHosts: [String] = []
    var candidateHosts: [String] = []
  }

  private static func extractHints(from url: URL, depth: Int = 0) -> URLHints {
    var hints = URLHints()
    guard depth <= 2, let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else {
      return hints
    }

    let primaryHost = normalizedHost(url)

    // Microsoft Entra ID tenant in path: https://login.microsoftonline.com/<tenant>/oauth2/...
    if primaryHost == "login.microsoftonline.com" {
      let pathSegments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
      if let tenant = pathSegments.first?.lowercased(),
        tenant.contains("."), !genericMicrosoftTenants.contains(tenant)
      {
        appendUnique(tenant, to: &hints.domains)
      }
    }

    for item in components.queryItems ?? [] {
      guard let raw = item.value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
      else { continue }
      let name = item.name.lowercased()
      switch name {
      case "login_hint", "email", "user", "username":
        let lowered = raw.lowercased()
        if lowered.contains("@") {
          appendUnique(lowered, to: &hints.emails)
          if let domain = emailDomain(lowered), !consumerEmailDomains.contains(domain) {
            appendUnique(domain, to: &hints.domains)
          }
        }
      case "hd", "domain_hint", "domain":
        let lowered = raw.lowercased()
        if lowered.contains(".") && !consumerEmailDomains.contains(lowered) {
          appendUnique(lowered, to: &hints.domains)
        }
      case "redirect_uri", "continue", "return_to", "next", "callback", "redirect", "state_url":
        if let nested = URL(string: raw),
          let scheme = nested.scheme?.lowercased(),
          scheme == "http" || scheme == "https"
        {
          if let nestedHost = normalizedHost(nested), !isLocalHost(nestedHost) {
            appendUnique(nestedHost, to: &hints.embeddedHosts)
          }
          let nestedHints = extractHints(from: nested, depth: depth + 1)
          for email in nestedHints.emails { appendUnique(email, to: &hints.emails) }
          for domain in nestedHints.domains { appendUnique(domain, to: &hints.domains) }
          for host in nestedHints.embeddedHosts { appendUnique(host, to: &hints.embeddedHosts) }
        }
      default:
        break
      }
    }

    for host in hints.embeddedHosts where !isLocalHost(host) && !isGenericAuthHost(host) {
      appendUnique(host, to: &hints.candidateHosts)
    }
    if let primaryHost, !isLocalHost(primaryHost) && !isGenericAuthHost(primaryHost) {
      appendUnique(primaryHost, to: &hints.candidateHosts)
    }
    return hints
  }

  private static func uniqueSpace(
    matchingEmail email: String,
    session: BrowserSession,
    accountsByProfile: [UUID: [ConnectedAccount]]
  ) -> UUID? {
    let matchingProfiles = session.profiles.filter { profile in
      (accountsByProfile[profile.id] ?? []).contains {
        $0.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == email
      }
    }
    guard matchingProfiles.count == 1, let profile = matchingProfiles.first else { return nil }
    return preferredSpaceID(forProfileID: profile.id, in: session)
  }

  private static func uniqueSpace(
    matchingDomain domain: String,
    session: BrowserSession,
    accountsByProfile: [UUID: [ConnectedAccount]]
  ) -> UUID? {
    let matchingProfiles = session.profiles.filter { profile in
      (accountsByProfile[profile.id] ?? []).contains {
        emailDomain($0.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) == domain
      }
    }
    guard matchingProfiles.count == 1, let profile = matchingProfiles.first else { return nil }
    return preferredSpaceID(forProfileID: profile.id, in: session)
  }

  private static func uniqueSpace(owningHost host: String, session: BrowserSession) -> UUID? {
    var matchingSpaces: [BrowserSpace] = []
    for space in session.spaces {
      let hasFavorite = session.favorites.contains {
        $0.profileID == space.profileID && normalizedHost($0.originalURL) == host
      }
      let hasTab = space.tabs.contains { normalizedHost($0.url) == host }
      if hasFavorite || hasTab {
        matchingSpaces.append(space)
      }
    }
    guard !matchingSpaces.isEmpty else { return nil }
    let profileIDs = Set(matchingSpaces.map(\.profileID))
    guard profileIDs.count == 1 else { return nil }
    if let current = matchingSpaces.first(where: { $0.id == session.selectedSpaceID }) {
      return current.id
    }
    return matchingSpaces.first?.id
  }

  private static func preferredSpaceID(forProfileID profileID: UUID, in session: BrowserSession)
    -> UUID?
  {
    let spaces = session.spaces.filter { $0.profileID == profileID }
    if let current = spaces.first(where: { $0.id == session.selectedSpaceID }) {
      return current.id
    }
    return spaces.first?.id
  }

  private static func normalizedHost(_ url: URL) -> String? {
    guard var host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !host.isEmpty
    else { return nil }
    if host.hasPrefix("www.") {
      host.removeFirst(4)
    }
    return host.isEmpty ? nil : host
  }

  private static func emailDomain(_ email: String) -> String? {
    let parts = email.split(separator: "@", maxSplits: 1)
    guard parts.count == 2 else { return nil }
    let domain = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
    return domain.isEmpty ? nil : domain
  }

  private static func isLocalHost(_ host: String) -> Bool {
    localHosts.contains(host) || host.hasSuffix(".local")
  }

  private static func isGenericAuthHost(_ host: String) -> Bool {
    genericAuthHosts.contains(host) || host.hasSuffix(".auth0.com")
  }

  private static func appendUnique(_ value: String, to array: inout [String]) {
    if !array.contains(value) { array.append(value) }
  }
}
