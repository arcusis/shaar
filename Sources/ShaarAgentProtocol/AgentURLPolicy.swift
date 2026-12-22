// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation

/// Coarse network scope classification used for SSRF and cross-origin navigation policy.
public enum AgentURLNetworkScope: String, Codable, Equatable, Sendable {
  case publicInternet
  case loopback
  case privateLAN
  case linkLocalOrMetadata
}

public enum AgentURLBlockReason: String, Codable, Equatable, Sendable {
  case empty
  case exceedsMaxLength
  case leadingOrTrailingWhitespace
  case controlCharacter
  case malformedURL
  case blockedScheme
  case missingHost
  case embeddedCredentials
  case invalidPort
  case webStoreOrigin
  case passwordManagerVault
  case controlPlaneLoopback
  case linkLocalOrMetadataIP
}

public enum AgentURLDecision: Equatable, Sendable {
  case allow(URL)
  case block(reason: AgentURLBlockReason, scheme: String?, message: String)

  public var isAllowed: Bool {
    if case .allow = self { return true }
    return false
  }

  public var allowedURL: URL? {
    if case .allow(let url) = self { return url }
    return nil
  }

  public var blockReason: AgentURLBlockReason? {
    if case .block(let reason, _, _) = self { return reason }
    return nil
  }
}

public enum AgentURLPolicy: Sendable {
  public static let maxURLLength: Int = 32_768

  public static let explicitlyBlockedSchemes: Set<String> = [
    "chrome",
    "chrome-untrusted",
    "chrome-search",
    "chrome-distiller",
    "chrome-native",
    "chrome-error",
    "chrome-extension",
    "extension",
    "devtools",
    "view-source",
    "file",
    "filesystem",
    "javascript",
    "data",
    "vbscript",
    "blob",
    "ftp",
    "ws",
    "wss",
    "about",
    "mailto",
    "tel",
    "webcal",
    "shaar",
    "shortcuts",
    "ssh",
    "vnc",
  ]

  private static let passwordManagerExactOrSubdomainHosts: [String] = [
    "bitwarden.com",
    "bitwarden.eu",
    "1password.com",
    "1password.eu",
    "1password.ca",
    "passwords.google.com",
    "passwords.icloud.com",
    "keepersecurity.com",
    "keepersecurity.eu",
    "keepersecurity.us",
    "keepersecurity.com.au",
    "keepersecurity.ca",
    "keepersecurity.jp",
    "lastpass.com",
    "lastpass.eu",
    "dashlane.com",
    "pass.proton.me",
    "vault.proton.me",
    "vault.zoho.com",
    "vault.zoho.eu",
    "nordpass.com",
  ]

  private static let webmailExactOrSubdomainHosts: [String] = [
    "mail.google.com",
    "outlook.office.com",
    "outlook.office365.com",
    "outlook.live.com",
    "outlook.cloud.microsoft",
    "mail.proton.me",
    "mail.yahoo.com",
  ]

  private static let sensitiveOriginExactOrSubdomainHosts: [String] = [
    // Payment processors
    "stripe.com",
    "stripe.network",
    "paypal.com",
    "paypalobjects.com",
    "pay.google.com",
    "payments.google.com",
    "adyen.com",
    "adyenpayments.com",
    "braintreegateway.com",
    "braintreepayments.com",
    "braintree-api.com",
    "applepay.apple.com",
    "apple-pay-gateway.apple.com",
    "apple-pay-gateway-cert.apple.com",
    // SSO and identity providers
    "accounts.google.com",
    "myaccount.google.com",
    "login.microsoftonline.com",
    "login.live.com",
    "login.microsoft.com",
    "account.live.com",
    "account.microsoft.com",
    "appleid.apple.com",
    "idmsa.apple.com",
    "account.apple.com",
    "okta.com",
    "oktapreview.com",
    "okta-emea.com",
    "auth0.com",
    "duosecurity.com",
    "duo.com",
    // Cloud consoles
    "console.aws.amazon.com",
    "console.cloud.google.com",
    "portal.azure.com",
    "dash.cloudflare.com",
  ]

  private static let awsIMDSv2IPv6Bytes: [UInt8] = [
    0xFD, 0x00, 0x0E, 0xC2, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x54,
  ]

  private static let ipv6LoopbackBytes: [UInt8] = [
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01,
  ]

  private static let ipv6UnspecifiedBytes: [UInt8] = [UInt8](repeating: 0, count: 16)

  public static func validateTabURL(
    _ urlString: String,
    blockedLoopbackPorts: Set<Int> = [],
    allowAboutBlank: Bool = false
  ) -> AgentURLDecision {
    validate(
      urlString,
      blockedLoopbackPorts: blockedLoopbackPorts,
      allowAboutBlank: allowAboutBlank
    )
  }

  public static func validateOpenURL(
    _ urlString: String,
    blockedLoopbackPorts: Set<Int> = [],
    allowAboutBlank: Bool = false
  ) -> AgentURLDecision {
    validate(
      urlString,
      blockedLoopbackPorts: blockedLoopbackPorts,
      allowAboutBlank: allowAboutBlank
    )
  }

  public static func isWebmailOrigin(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      return false
    }
    guard let rawHost = url.host, !rawHost.isEmpty else {
      return false
    }
    let host = normalizeHost(rawHost)
    return webmailExactOrSubdomainHosts.contains { hostMatchesDomain(host, domain: $0) }
  }

  public static func isSensitiveOrigin(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      return false
    }
    guard let rawHost = url.host, !rawHost.isEmpty else {
      return false
    }
    let host = normalizeHost(rawHost)
    if passwordManagerExactOrSubdomainHosts.contains(where: { hostMatchesDomain(host, domain: $0) })
    {
      return true
    }
    if webmailExactOrSubdomainHosts.contains(where: { hostMatchesDomain(host, domain: $0) }) {
      return true
    }
    return sensitiveOriginExactOrSubdomainHosts.contains { hostMatchesDomain(host, domain: $0) }
  }

  private static let authOriginExactOrSubdomainHosts: [String] = [
    "accounts.google.com",
    "myaccount.google.com",
    "login.microsoftonline.com",
    "login.live.com",
    "login.microsoft.com",
    "account.live.com",
    "account.microsoft.com",
    "appleid.apple.com",
    "idmsa.apple.com",
    "account.apple.com",
    "okta.com",
    "oktapreview.com",
    "okta-emea.com",
    "auth0.com",
    "duosecurity.com",
    "duo.com",
  ]

  private static let authPathTokens: Set<String> = [
    "login", "signin", "logout", "signout", "oauth", "oauth2", "oauthcallback", "oauth2callback",
    "authorize", "auth", "sso", "saml", "oidc", "reset", "resetpassword", "passwordreset",
    "forgot", "forgotpassword", "recover", "recovery", "magic", "magiclink", "verify", "confirm",
    "activate", "unsubscribe", "callback", "consent", "grant", "invite", "2fa", "mfa",
    "passkey", "webauthn", "password", "otp",
  ]

  private static let authQueryParameterNames: Set<String> = [
    "oauth", "oauth_token", "reset_token", "recovery_token", "magic_token", "magic_link",
    "login_token", "auth_token", "id_token", "access_token", "verification_token",
    "password_reset_token", "token", "ticket", "sig", "signature", "jwt", "nonce", "otp",
    "session", "session_id", "sessionid", "challenge", "code_challenge", "hmac",
  ]

  /// These mean sign-in only next to another parameter of a sign-in. Alone they are a country
  /// code, a product code or a filter.
  private static let ambiguousAuthQueryParameterNames: Set<String> = ["code", "state", "scope"]

  private static let authCompanionQueryParameterNames: Set<String> = [
    "client_id", "response_type", "redirect_uri",
  ]

  /// Words that may stand next to a sign-in word in one part of a path, as in `verify-email`.
  private static let authPathFillers: Set<String> = [
    "email", "mail", "account", "user", "link", "code", "token", "session", "your", "my", "new",
    "page", "form", "start", "complete", "request", "change", "update", "with", "google", "apple",
    "github", "microsoft", "facebook", "accept", "set", "users", "address", "phone",
  ]

  private static let authWords = authPathTokens.union(authPathFillers)

  /// The part after one of these is a title, as in `/wiki/Password`.
  private static let titleContainers: Set<String> = [
    "wiki", "article", "articles", "blog", "news", "tag", "tags", "topic", "topics", "dictionary",
  ]

  /// Parameters whose value says what to do, as in `?action=delete`.
  private static let actionParameterNames: Set<String> = [
    "a", "act", "action", "btn", "button", "cmd", "command", "do", "event", "func", "function",
    "intent", "m", "method", "mode", "op", "operation", "perform", "task",
  ]

  /// Parameters that confirm something with their name alone, as in `?confirm=1`.
  private static let confirmingParameterNames: Set<String> = [
    "activate", "authorize", "confirm", "grant", "logout", "signout", "verify",
  ]

  /// What follows one of these in a path is often a one-time secret.
  private static let secretPathMarkers = authPathTokens.union([
    "verification", "confirmation", "activation", "invites", "invitation", "invitations", "join",
    "token", "secret", "key", "session",
  ])

  private static let wordsAroundASecret = secretPathMarkers.union(authPathFillers)

  private static let openRedirectPathSegments: Set<String> = [
    "redirect", "redir", "out", "go", "goto", "jump", "bounce", "track", "click", "away",
    "leave", "exit",
  ]

  private static let openRedirectQueryParameterNames: Set<String> = [
    "next", "url", "redirect", "redirect_url", "redirecturi", "redirect_uri", "redirectto",
    "redirect_to", "return", "return_to", "return_url", "returnurl", "rurl", "relaystate",
    "relay_state", "continue", "goto", "dest", "destination", "target", "to", "u", "r",
    "callback", "callback_url", "callbackurl", "forward", "forward_url",
  ]

  private static let privateLANDomainSuffixes: [String] = [
    "local", "internal", "home.arpa", "lan", "home", "corp", "intranet", "localdomain", "box",
    "private", "localnet",
  ]

  private static let exfilQueryParameterNames: Set<String> = [
    "body", "content", "data", "email", "message", "msg", "text", "subject", "payload",
    "token", "secret", "code", "key", "cookie", "session", "invoice", "exfil", "leak",
    "d", "p", "b64", "base64", "html", "note", "reply", "draft",
    "q", "s", "v", "k", "c", "m", "t", "e", "x", "u", "a", "b",
    "val", "value", "info", "raw", "chunk", "part", "hex", "enc", "encoded", "out",
    "dump", "steal", "capture", "log",
  ]

  private static let exfilPathSegments: Set<String> = [
    "exfil", "leak", "steal", "dump", "beacon", "collect", "harvest", "ingest", "drop", "capture",
  ]

  private static let exfilSubdomainLabels: Set<String> = [
    "exfil", "leak", "steal", "beacon", "collect", "drop", "dump",
  ]

  /// Classifies the network scope of an `http`/`https` URL for SSRF protection.
  public static func networkScope(for url: URL) -> AgentURLNetworkScope? {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let rawHost = url.host, !rawHost.isEmpty
    else {
      return nil
    }
    return networkScope(forHost: rawHost)
  }

  /// Classifies the network scope of a hostname or IP literal.
  public static func networkScope(forHost rawHost: String) -> AgentURLNetworkScope? {
    let host = normalizeHost(rawHost)
    guard !host.isEmpty else { return nil }
    let ipv6Bytes = host.contains(":") ? parseIPv6Bytes(host) : nil

    if isLinkLocalOrMetadataHost(host, ipv6Bytes: ipv6Bytes) {
      return .linkLocalOrMetadata
    }
    if isLoopbackHost(host, ipv6Bytes: ipv6Bytes) {
      return .loopback
    }
    if isPrivateLANHost(host, ipv6Bytes: ipv6Bytes) {
      return .privateLAN
    }
    return .publicInternet
  }

  /// Returns `true` when `url` represents a sign-in, OAuth, password-reset, magic-link,
  /// callback, logout, unsubscribe, or consent flow that requires confirmation under `.ask`.
  public static func isAuthOrAccountFlowURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      return false
    }
    guard let rawHost = url.host, !rawHost.isEmpty else {
      return false
    }
    let host = normalizeHost(rawHost)
    if authOriginExactOrSubdomainHosts.contains(where: { hostMatchesDomain(host, domain: $0) }) {
      return true
    }

    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let normalizedPath = normalizePath(components?.percentEncodedPath ?? url.path).lowercased()
    if containsAuthPathSignal(normalizedPath) {
      return true
    }

    if let rawFragment = components?.percentEncodedFragment, !rawFragment.isEmpty {
      let decodedFragment = percentDecodePasses(rawFragment)
      if !decodedFragment.converged {
        return true
      }
      for pass in decodedFragment.passes {
        let normalizedFragment = normalizeDecodedTextForPolicy(pass)
        if containsAuthPathSignal(normalizedFragment) {
          return true
        }
        if normalizedFragment.contains("access_token=") || normalizedFragment.contains("id_token=")
          || normalizedFragment.contains("token=") || normalizedFragment.contains("session=")
          || normalizedFragment.contains("hmac=")
          || areSignInParameters(Set(extractKeyValuePairs(from: pass).map(\.name)))
        {
          return true
        }
      }
    }

    let rawQuery = components?.percentEncodedQuery ?? ""
    if !rawQuery.isEmpty {
      let queryDecode = percentDecodeIterativeWithConvergence(rawQuery)
      if !queryDecode.converged {
        return true
      }
    }
    let queryPairs = rawQuery.isEmpty ? [] : extractKeyValuePairs(from: rawQuery)
    return areSignInParameters(Set(queryPairs.map(\.name)))
  }

  private static func areSignInParameters(_ names: Set<String>) -> Bool {
    if !names.isDisjoint(with: authQueryParameterNames) { return true }
    let companions = names.intersection(authCompanionQueryParameterNames)
    if companions.contains("redirect_uri") && companions.count > 1 { return true }
    let ambiguous = names.intersection(ambiguousAuthQueryParameterNames)
    return ambiguous.count + min(companions.count, 1) > 1
  }

  /// Returns `true` when the address itself says that opening it changes something, as in
  /// `/account/delete?id=5`, `?action=delete`, `?delete=5` or `?do=logout`. Only whole parts of a
  /// path count.
  public static func isURLWithEffect(_ url: URL) -> Bool {
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let path = normalizePath(components?.percentEncodedPath ?? url.path)
    let route = normalizePath(components?.percentEncodedFragment ?? "")
    let isRoute = ["/", "!/"].contains { components?.fragment?.hasPrefix($0) ?? false }
    if namesAnEffect(path) || (isRoute && namesAnEffect(route)) { return true }
    return queryParts(components?.percentEncodedQuery ?? "").contains(where: isEffectParameter)
  }

  private static func namesAnEffect(_ path: String) -> Bool {
    path.split(whereSeparator: { "/?&=#;".contains($0) }).contains { isEffectPart(String($0)) }
  }

  private static func isEffectPart(_ part: String) -> Bool {
    AgentEffectWords.isEffect(stripPathSegmentExtension(part))
  }

  private static func isEffectParameter(_ name: String, _ rawValue: String?) -> Bool {
    let isEffectName = isEffectPart(name) || confirmingParameterNames.contains(name)
    guard let rawValue else { return isEffectName }
    let value = normalizeDecodedTextForPolicy(percentDecodeIterative(rawValue))
    if isEffectName { return !["", "0", "false", "no"].contains(value) }
    let plainName = name.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    return actionParameterNames.contains(plainName) && (isEffectPart(value) || isAuthPart(value))
  }

  /// Every parameter of a query, also one without a value as in `?logout`.
  private static func queryParts(_ query: String) -> [(name: String, value: String?)] {
    query.split { "&?;#".contains($0) }.map { part in
      let sides = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      return (normalizeDecodedQueryName(String(sides[0])), sides.count > 1 ? String(sides[1]) : nil)
    }
  }

  private static func words(in text: String) -> [String] { AgentEffectWords.words(in: text) }

  private static func pathPartsWithoutTitles(_ path: String) -> [String] {
    var parts: [String] = []
    var isAfterContainer = false
    for part in path.split(whereSeparator: { "/?&=#;".contains($0) }).map(String.init) {
      if !isAfterContainer { parts.append(part) }
      isAfterContainer = titleContainers.contains(part)
    }
    return parts
  }

  /// Returns `true` when `url` looks like an open-redirect endpoint or carries a redirect
  /// parameter targeting another URL or an authentication/account flow path.
  public static func isOpenRedirectURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      return false
    }
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let normalizedPath = normalizePath(components?.percentEncodedPath ?? url.path).lowercased()
    let pathSegments = normalizedPath.split(separator: "/").map(String.init)
    let rawQuery = components?.percentEncodedQuery ?? ""
    let queryPairs = rawQuery.isEmpty ? [] : extractKeyValuePairs(from: rawQuery)
    let rawFragment = components?.percentEncodedFragment ?? ""

    // An address inside the path, as in `/r/https://other.example/`.
    if pathSegments.contains(where: { $0 == "http:" || $0 == "https:" }) { return true }

    if pathSegments.contains(where: { isOpenRedirectPathSegment($0) })
      && (!rawQuery.isEmpty || !rawFragment.isEmpty)
    {
      return true
    }

    // Catch `/url?q=...` and `/url.php?q=...` style redirectors.
    if pathSegments.contains(where: { $0 == "url" || stripPathSegmentExtension($0) == "url" })
      && queryPairs.contains(where: { $0.name == "q" && !$0.value.isEmpty })
    {
      return true
    }

    for (name, rawValue) in queryPairs where !rawValue.isEmpty {
      if holdsAnAddress(rawValue) { return true }
      if openRedirectQueryParameterNames.contains(name)
        && isRedirectTargetValue(rawValue, paramName: name)
      {
        return true
      }
    }

    // Inspect fragment-carried redirect parameters and SPA redirect routes.
    if !rawFragment.isEmpty {
      let decodedFragment = percentDecodePasses(rawFragment)
      if !decodedFragment.converged {
        return true
      }
      for pass in decodedFragment.passes {
        let normalizedFragment = normalizeDecodedTextForPolicy(pass)
        let routePart =
          normalizedFragment.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
        let routeSegments = routePart.replacingOccurrences(of: "\\", with: "/")
          .split(separator: "/")
          .map(String.init)
        if normalizedFragment.contains("?") || normalizedFragment.contains("=") {
          if routeSegments.contains(where: { isOpenRedirectPathSegment($0) }) {
            return true
          }
        }
        for (name, value) in extractKeyValuePairs(from: pass) {
          guard !value.isEmpty else { continue }
          if routeSegments.contains(where: { $0 == "url" || stripPathSegmentExtension($0) == "url" }
          ) && name == "q" {
            return true
          }
          if holdsAnAddress(value)
            || (openRedirectQueryParameterNames.contains(name)
              && isRedirectTargetValue(value, paramName: name))
          {
            return true
          }
        }
      }
    }
    return false
  }

  /// Forgiving single-pass percent-decoder that decodes every valid `%XX` hex pair while leaving
  /// lone or malformed `%` sequences intact, so trailing `%25` / `%` bytes cannot poison subsequent
  /// decode passes into failing and returning `nil`.
  internal static func percentDecodeLossy(_ raw: String) -> String {
    let bytes = Array(raw.utf8)
    guard bytes.contains(0x25) else { return raw }
    var decoded: [UInt8] = []
    decoded.reserveCapacity(bytes.count)
    var index = 0
    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x25,  // '%'
        index + 2 < bytes.count,
        let hi = hexNibble(bytes[index + 1]),
        let lo = hexNibble(bytes[index + 2])
      {
        decoded.append((hi << 4) | lo)
        index += 3
      } else {
        decoded.append(byte)
        index += 1
      }
    }
    return String(decoding: decoded, as: UTF8.self)
  }

  private static func hexNibble(_ byte: UInt8) -> UInt8? {
    if byte >= 0x30 && byte <= 0x39 {
      return byte - 0x30
    }
    if byte >= 0x41 && byte <= 0x46 {
      return byte - 0x41 + 10
    }
    if byte >= 0x61 && byte <= 0x66 {
      return byte - 0x61 + 10
    }
    return nil
  }

  internal static let defaultMaxPercentDecodePasses: Int = 16

  internal static func percentDecodeIterative(
    _ raw: String,
    maxPasses: Int = defaultMaxPercentDecodePasses
  ) -> String {
    percentDecodeIterativeWithConvergence(raw, maxPasses: maxPasses).decoded
  }

  internal static func percentDecodeIterativeWithConvergence(
    _ raw: String,
    maxPasses: Int = defaultMaxPercentDecodePasses
  ) -> (decoded: String, converged: Bool) {
    var current = raw
    for _ in 0..<maxPasses {
      let next = percentDecodeLossy(current)
      if next == current {
        return (current, true)
      }
      current = next
    }
    return (current, percentDecodeLossy(current) == current)
  }

  static func percentDecodePasses(
    _ raw: String,
    maxPasses: Int = defaultMaxPercentDecodePasses
  ) -> (passes: [String], converged: Bool) {
    var passes: [String] = [raw]
    var current = raw
    for _ in 0..<maxPasses {
      let next = percentDecodeLossy(current)
      if next == current {
        return (passes, true)
      }
      passes.append(next)
      current = next
    }
    return (passes, percentDecodeLossy(current) == current)
  }

  private static func stripC0ControlsAndInvisibles(_ text: String) -> String {
    var view = String.UnicodeScalarView()
    view.reserveCapacity(text.unicodeScalars.count)
    for scalar in text.unicodeScalars {
      let v = scalar.value
      if v <= 0x1F || v == 0x7F || (v >= 0x80 && v <= 0x9F)
        || isDisallowedInvisibleOrControlScalar(scalar)
        || scalar.properties.isDefaultIgnorableCodePoint
        || scalar.properties.generalCategory == .format
      {
        continue
      }
      view.append(scalar)
    }
    return String(view)
  }

  private static func normalizeDecodedTextForPolicy(_ raw: String) -> String {
    let stripped = stripC0ControlsAndInvisibles(raw)
    let nfkc = stripped.precomposedStringWithCompatibilityMapping
    let postStripped = stripC0ControlsAndInvisibles(nfkc)
    return postStripped.lowercased()
  }

  private static func normalizeDecodedQueryName(_ raw: String) -> String {
    let decoded = percentDecodeIterative(raw)
    return normalizeDecodedTextForPolicy(decoded).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func stripPathSegmentExtension(_ segment: String) -> String {
    var base = segment
    if let semiIndex = base.firstIndex(of: ";") {
      base = String(base[..<semiIndex])
    }
    if let dotIndex = base.firstIndex(of: "."), dotIndex > base.startIndex {
      return String(base[..<dotIndex])
    }
    return base
  }

  private static func isOpenRedirectPathSegment(_ segment: String) -> Bool {
    openRedirectPathSegments.contains(segment)
      || openRedirectPathSegments.contains(stripPathSegmentExtension(segment))
  }

  private static func extractKeyValuePairs(from raw: String) -> [(name: String, value: String)] {
    var pairs: [(name: String, value: String)] = []
    let segments = raw.split { ch in
      ch == "&" || ch == "?" || ch == ";" || ch == "#"
    }
    for segment in segments {
      guard let eqIndex = segment.firstIndex(of: "=") else { continue }
      let rawName = String(segment[..<eqIndex])
      let rawValue = String(segment[segment.index(after: eqIndex)...])
      let name = normalizeDecodedQueryName(rawName)
      guard !name.isEmpty else { continue }
      pairs.append((name: name, value: rawValue))
    }
    return pairs
  }

  private static func hasBlockedSchemePrefix(_ candidate: String) -> Bool {
    guard let colonIndex = candidate.firstIndex(of: ":") else { return false }
    let prefix = String(candidate[..<colonIndex])
    return explicitlyBlockedSchemes.contains(prefix)
  }

  /// The name of a parameter does not matter: a value that is a web address can be a place to
  /// forward to.
  private static func holdsAnAddress(_ rawValue: String) -> Bool {
    percentDecodePasses(rawValue).passes.contains { pass in
      normalizeDecodedTextForPolicy(pass).split { ",;| \t\n".contains($0) }
        .contains { startsWithAddress(String($0)) }
    }
  }

  /// Browsers also open `http:/other.example` and `http:other.example`.
  private static func startsWithAddress(_ text: String) -> Bool {
    ["http:", "https:", "//", "/\\", "\\/", "\\\\"].contains { text.hasPrefix($0) }
  }

  private static func isRedirectTargetValue(_ rawValue: String, paramName: String) -> Bool {
    if paramName == "relaystate" || paramName == "relay_state" {
      return true
    }
    let decoded = percentDecodePasses(rawValue)
    if !decoded.converged {
      return true
    }
    for pass in decoded.passes {
      let candidate = normalizeDecodedTextForPolicy(pass)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if startsWithAddress(candidate) || hasBlockedSchemePrefix(candidate)
        || containsAuthPathSignal(candidate)
      {
        return true
      }
    }
    return false
  }

  private static func containsAuthPathSignal(_ pathOrFragment: String) -> Bool {
    let decoded = percentDecodePasses(pathOrFragment)
    if !decoded.converged {
      return true
    }
    for pass in decoded.passes {
      let candidate = normalizeDecodedTextForPolicy(pass)
        .replacingOccurrences(of: "\\", with: "/")
      if pathPartsWithoutTitles(candidate).contains(where: isAuthPart) { return true }
    }
    return false
  }

  /// `true` if one whole part of a path is about signing in, as in `sign-in`, `login.php` or
  /// `verify-email`, but not for a title that contains such a word.
  private static func isAuthPart(_ part: String) -> Bool {
    let words = words(in: stripPathSegmentExtension(part))
    let name = words.joined()
    if authPathTokens.contains(name) { return true }
    return words.count <= 3 && AgentEffectWords.isMade(name, of: authWords)
      && !AgentEffectWords.isMade(name, of: authPathFillers)
  }

  /// Returns `true` when `url` carries a query, fragment, path, or subdomain data payload that
  /// could exfiltrate page or email content to a different origin.
  public static func hasCrossOriginExfilPayload(_ url: URL) -> Bool {
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    if let query = components?.percentEncodedQuery, !query.isEmpty {
      if query.utf8.count >= 16 {
        return true
      }
      if !query.contains("=") && query.utf8.count >= 8 {
        return true
      }
      let queryPairs = extractKeyValuePairs(from: query)
      var nonEmptyCount = 0
      for (name, rawValue) in queryPairs {
        let decodedValue = percentDecodeIterativeWithConvergence(rawValue)
        if !decodedValue.converged {
          return true
        }
        let value = normalizeDecodedTextForPolicy(decodedValue.decoded)
        if !value.isEmpty {
          nonEmptyCount += 1
        }
        if exfilQueryParameterNames.contains(name) && !value.isEmpty {
          return true
        }
        if value.utf8.count >= 12 {
          return true
        }
      }
      if nonEmptyCount >= 2 {
        return true
      }
    }
    if let fragment = components?.percentEncodedFragment, !fragment.isEmpty {
      if fragment.utf8.count >= 16 {
        return true
      }
      if fragment.contains("=") {
        for (name, rawValue) in extractKeyValuePairs(from: fragment) {
          let decodedValue = percentDecodeIterativeWithConvergence(rawValue)
          if !decodedValue.converged {
            return true
          }
          let value = normalizeDecodedTextForPolicy(decodedValue.decoded)
          if exfilQueryParameterNames.contains(name) && !value.isEmpty {
            return true
          }
          if value.utf8.count >= 12 {
            return true
          }
        }
      }
    }

    // Path-based exfiltration indicators (explicit exfil keywords or long encoded/hex segments).
    let rawPath = components?.percentEncodedPath ?? url.path
    if rawPath.utf8.count >= 128 {
      return true
    }
    let pathDecode = percentDecodeIterativeWithConvergence(rawPath)
    if !pathDecode.converged {
      return true
    }
    let decodedPath = pathDecode.decoded
    let pathSegments = decodedPath.split(separator: "/").map(String.init)
    for segment in pathSegments {
      let lower = segment.lowercased()
      if exfilPathSegments.contains(lower) {
        return true
      }
      if segment.utf8.count >= 64 || looksLikeEncodedExfilToken(segment) {
        return true
      }
    }

    // Subdomain-based DNS exfiltration indicators.
    if let rawHost = url.host, !rawHost.isEmpty {
      let host = normalizeHost(rawHost)
      if !host.contains(":") && parseIPv4Address(host) == nil {
        let labels = host.split(separator: ".").map(String.init)
        if labels.count >= 5 {
          return true
        }
        if labels.count >= 3 {
          for label in labels.dropLast(2) {
            if exfilSubdomainLabels.contains(label) {
              return true
            }
            if label.utf8.count >= 24 || (label.utf8.count >= 20 && isAllHex(label)) {
              return true
            }
          }
        }
      }
    }

    return false
  }

  private static func isAllHex(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    return text.unicodeScalars.allSatisfy { scalar in
      let v = scalar.value
      return (v >= 0x30 && v <= 0x39)
        || (v >= 0x41 && v <= 0x46)
        || (v >= 0x61 && v <= 0x66)
    }
  }

  private static func looksLikeEncodedExfilToken(_ segment: String) -> Bool {
    guard segment.utf8.count >= 20 else { return false }
    if isAllHex(segment) {
      return true
    }
    var hasUpper = false
    var hasLower = false
    var hasDigit = false
    var hasPaddingOrSymbol = false
    for scalar in segment.unicodeScalars {
      let v = scalar.value
      if v >= 0x41 && v <= 0x5A {
        hasUpper = true
      } else if v >= 0x61 && v <= 0x7A {
        hasLower = true
      } else if v >= 0x30 && v <= 0x39 {
        hasDigit = true
      } else if v == 0x3D || v == 0x2B || v == 0x5F {  // '=', '+', '_'
        hasPaddingOrSymbol = true
      } else if v == 0x2D {  // '-'
        continue
      } else {
        return false
      }
    }
    let classCount =
      (hasUpper ? 1 : 0) + (hasLower ? 1 : 0) + (hasDigit ? 1 : 0)
      + (hasPaddingOrSymbol ? 1 : 0)
    return classCount >= 2
  }

  public static func redactedHrefForSnapshot(
    _ rawHref: String,
    blockedLoopbackPorts: Set<Int> = []
  ) -> String {
    if rawHref.isEmpty {
      return ""
    }

    if let extracted = extractSmuggledOrRawScheme(rawHref) {
      if extracted != "http" && extracted != "https" {
        return "[blocked-scheme:\(sanitizeSchemeLabel(extracted))]"
      }
      return redactedTagOrOriginal(
        for: validateTabURL(rawHref, blockedLoopbackPorts: blockedLoopbackPorts),
        original: stripQueryAndFragment(from: rawHref)
      )
    }

    if containsDisallowedControlOrInvisibleCharacter(rawHref) {
      return "[blocked-url:invalid]"
    }

    let trimmed = trimASCIIWhitespace(rawHref)
    if trimmed.hasPrefix("\\\\") || trimmed.hasPrefix("/\\") || trimmed.hasPrefix("\\/") {
      let synthesized = "https://" + trimmed.dropFirst(2)
      let decision = validateTabURL(synthesized, blockedLoopbackPorts: blockedLoopbackPorts)
      switch decision {
      case .allow:
        return "[blocked-url:invalid]"
      case .block(let reason, _, _):
        return redactedTag(for: reason)
      }
    }

    if trimmed.hasPrefix("//") {
      let synthesized = "https:" + trimmed
      return redactedTagOrOriginal(
        for: validateTabURL(synthesized, blockedLoopbackPorts: blockedLoopbackPorts),
        original: stripQueryAndFragment(from: trimmed)
      )
    }

    // Preserve only plain names of a place on the page (e.g. "#section"). A route such as
    // "#/reset/…" can hold a secret.
    if trimmed.hasPrefix("#") && !trimmed.contains(where: { "?=/;%\\".contains($0) }) {
      return rawHref
    }
    return stripQueryAndFragment(from: rawHref)
  }

  /// Leaves out the query, the fragment, everything after a `;`, and what follows a part such as
  /// `reset` or `invite`, because that is where links in mails keep their one-time secrets.
  private static func stripQueryAndFragment(from rawHref: String) -> String {
    let cutIndex = rawHref.firstIndex { "?#;".contains($0) } ?? rawHref.endIndex
    let address = rawHref[..<cutIndex]
    let pathStart = startOfPath(in: address)
    let parts = address[pathStart...].split(omittingEmptySubsequences: false) {
      $0 == "/" || $0 == "\\"
    }
    guard let marker = parts.firstIndex(where: isSecretMarker) else { return String(address) }
    let shown = holdsMoreThanAMarker(parts[marker]) ? parts[..<marker] : parts[...marker]
    guard parts[shown.endIndex...].contains(where: { !$0.isEmpty }) else { return String(address) }
    return address[..<pathStart] + shown.joined(separator: "/") + "/[hidden]"
  }

  private static func decodedPart(_ part: Substring) -> String {
    normalizeDecodedTextForPolicy(percentDecodeIterative(String(part)))
  }

  private static func startOfPath(in address: Substring) -> Substring.Index {
    guard let slashes = address.range(of: "//"),
      slashes.lowerBound == address.startIndex || address[..<slashes.lowerBound].hasSuffix(":")
    else { return address.startIndex }
    return address[slashes.upperBound...].firstIndex(of: "/") ?? address.endIndex
  }

  /// `true` for `reset`, `accept-invite` and `verifyEmail`, and also for `reset-5f3a`, where the
  /// secret stands in the same part.
  private static func isSecretMarker(_ part: Substring) -> Bool {
    let words = words(in: decodedPart(part))
    return words.contains(where: secretPathMarkers.contains)
      || (!words.isEmpty && AgentEffectWords.isMade(words.joined(), of: wordsAroundASecret)
        && !AgentEffectWords.isMade(words.joined(), of: authPathFillers))
  }

  private static func holdsMoreThanAMarker(_ part: Substring) -> Bool {
    let text = decodedPart(part)
    return text.contains { "/\\=".contains($0) }
      || !AgentEffectWords.isMade(
        words(in: stripPathSegmentExtension(text)).joined(), of: wordsAroundASecret)
  }

  // MARK: - Core Validation

  private static func validate(
    _ urlString: String,
    blockedLoopbackPorts: Set<Int>,
    allowAboutBlank: Bool
  ) -> AgentURLDecision {
    if urlString.isEmpty {
      return .block(reason: .empty, scheme: nil, message: "URL must not be empty.")
    }

    if urlString.utf8.count > maxURLLength {
      return .block(
        reason: .exceedsMaxLength,
        scheme: extractSmuggledOrRawScheme(urlString),
        message: "URL exceeds maximum length of \(maxURLLength) bytes."
      )
    }

    if containsDisallowedControlOrInvisibleCharacter(urlString) {
      return .block(
        reason: .controlCharacter,
        scheme: extractSmuggledOrRawScheme(urlString),
        message: "URL contains disallowed control, zero-width, BiDi, or Unicode Tag characters."
      )
    }

    if hasLeadingOrTrailingWhitespace(urlString) {
      return .block(
        reason: .leadingOrTrailingWhitespace,
        scheme: extractSmuggledOrRawScheme(urlString),
        message: "URL must not have leading or trailing whitespace."
      )
    }

    guard let rawScheme = extractStrictScheme(urlString) else {
      return .block(
        reason: .malformedURL,
        scheme: nil,
        message: "URL is missing a valid scheme."
      )
    }

    let scheme = rawScheme.lowercased()

    if allowAboutBlank && scheme == "about" && urlString.lowercased() == "about:blank" {
      if let aboutBlank = URL(string: "about:blank") {
        return .allow(aboutBlank)
      }
    }

    guard scheme == "http" || scheme == "https" else {
      return .block(
        reason: .blockedScheme,
        scheme: scheme,
        message: "URL scheme '\(scheme):' is blocked; only http and https are allowed."
      )
    }

    let afterColonIndex = urlString.index(urlString.startIndex, offsetBy: rawScheme.count + 1)
    let afterColon = urlString[afterColonIndex...]
    guard afterColon.hasPrefix("//") else {
      return .block(
        reason: .malformedURL,
        scheme: scheme,
        message: "HTTP(S) URL must include '//' authority prefix."
      )
    }

    let authorityStart = afterColon.index(afterColon.startIndex, offsetBy: 2)
    let remainder = afterColon[authorityStart...]
    let authorityEnd =
      remainder.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? remainder.endIndex
    let authority = remainder[..<authorityEnd]

    if authority.isEmpty {
      return .block(reason: .missingHost, scheme: scheme, message: "URL host must not be empty.")
    }

    if authority.contains("\\") {
      return .block(
        reason: .malformedURL,
        scheme: scheme,
        message: "URL authority must not contain backslashes."
      )
    }

    if authority.contains("@") {
      return .block(
        reason: .embeddedCredentials,
        scheme: scheme,
        message: "URLs with embedded credentials are not allowed."
      )
    }

    if authority.contains("%") {
      return .block(
        reason: .malformedURL,
        scheme: scheme,
        message: "URL host must not contain percent-encoding or IPv6 zone identifiers."
      )
    }

    if let portError = validateExplicitAuthorityPort(authority) {
      return .block(reason: .invalidPort, scheme: scheme, message: portError)
    }

    let isBracketedIPv6Authority = authority.hasPrefix("[")

    let authorityHost: Substring
    if isBracketedIPv6Authority {
      guard let closingBracket = authority.firstIndex(of: "]") else {
        return .block(
          reason: .malformedURL,
          scheme: scheme,
          message: "Malformed IPv6 host literal."
        )
      }
      authorityHost = authority[...closingBracket]
    } else if let colonIndex = authority.firstIndex(of: ":") {
      authorityHost = authority[..<colonIndex]
    } else {
      authorityHost = authority
    }

    guard !authorityHost.isEmpty else {
      return .block(reason: .missingHost, scheme: scheme, message: "URL host must not be empty.")
    }

    if !authorityHost.utf8.allSatisfy({ $0 < 0x80 }), let converted = withASCIIHost(urlString),
      converted.utf8.count <= maxURLLength
    {
      return validate(
        converted, blockedLoopbackPorts: blockedLoopbackPorts, allowAboutBlank: allowAboutBlank)
    }

    guard isStrictASCIIHost(String(authorityHost), isIPv6: isBracketedIPv6Authority) else {
      return .block(
        reason: .malformedURL,
        scheme: scheme,
        message: "URL host must be canonical ASCII or punycode without raw non-ASCII characters."
      )
    }

    guard let components = URLComponents(string: urlString), let url = components.url else {
      return .block(
        reason: .malformedURL,
        scheme: scheme,
        message: "URL could not be parsed."
      )
    }

    if components.user != nil || components.password != nil || url.user != nil
      || url.password != nil
    {
      return .block(
        reason: .embeddedCredentials,
        scheme: scheme,
        message: "URLs with embedded credentials are not allowed."
      )
    }

    // Note: Do not reject `%` on `components.percentEncodedHost` here because modern Foundation
    // decodes valid ASCII punycode (`xn--...`) to Unicode and re-encodes it with `%` escapes;
    // raw `authority.contains("%")` and `isStrictASCIIHost(authorityHost)` above already reject
    // percent-encoded hosts, zone IDs, and raw non-ASCII hosts.

    guard let parsedHost = components.host, !parsedHost.isEmpty else {
      return .block(reason: .missingHost, scheme: scheme, message: "URL host must not be empty.")
    }

    if let port = components.port, !(1...65535).contains(port) {
      return .block(
        reason: .invalidPort,
        scheme: scheme,
        message: "URL port \(port) is out of valid range 1...65535."
      )
    }

    let host = normalizeHost(String(authorityHost))
    if host.isEmpty {
      return .block(reason: .missingHost, scheme: scheme, message: "URL host must not be empty.")
    }

    // Validate binary IPv6 syntax strictly when bracketed or colon-delimited.
    let parsedIPv6Bytes: [UInt8]?
    if isBracketedIPv6Authority || host.contains(":") {
      guard let ipv6 = parseIPv6Bytes(host) else {
        return .block(
          reason: .malformedURL,
          scheme: scheme,
          message: "Malformed IPv6 host literal."
        )
      }
      parsedIPv6Bytes = ipv6
    } else {
      parsedIPv6Bytes = nil
    }

    let pathDecode = percentDecodeIterativeWithConvergence(components.percentEncodedPath)
    if !pathDecode.converged {
      return .block(
        reason: .malformedURL,
        scheme: scheme,
        message: "URL path contains excessive nested percent-encoding."
      )
    }
    let paths = possiblePaths(components.percentEncodedPath)

    if paths.contains(where: { isWebStoreOrigin(host: host, normalizedPath: $0) }) {
      return .block(
        reason: .webStoreOrigin,
        scheme: scheme,
        message: "Web Store origins are blocked for agent access."
      )
    }

    if paths.contains(where: { isPasswordManagerVault(host: host, normalizedPath: $0) }) {
      return .block(
        reason: .passwordManagerVault,
        scheme: scheme,
        message: "Password manager web vaults are blocked for agent access."
      )
    }

    if isLinkLocalOrMetadataHost(host, ipv6Bytes: parsedIPv6Bytes) {
      return .block(
        reason: .linkLocalOrMetadataIP,
        scheme: scheme,
        message: "Link-local and cloud metadata addresses are blocked for agent access."
      )
    }

    if isUnspecifiedHost(host, ipv6Bytes: parsedIPv6Bytes) {
      return .block(
        reason: .controlPlaneLoopback,
        scheme: scheme,
        message: "Unspecified bind addresses (0.0.0.0/8 and ::) are blocked for agent access."
      )
    }

    if !blockedLoopbackPorts.isEmpty && isLoopbackHost(host, ipv6Bytes: parsedIPv6Bytes) {
      let effectivePort = components.port ?? (scheme == "https" ? 443 : 80)
      if blockedLoopbackPorts.contains(effectivePort) {
        return .block(
          reason: .controlPlaneLoopback,
          scheme: scheme,
          message: "Loopback control-plane port \(effectivePort) is blocked."
        )
      }
    }

    return .allow(url)
  }

  // MARK: - Redaction Helpers

  private static func redactedTagOrOriginal(
    for decision: AgentURLDecision,
    original: String
  ) -> String {
    switch decision {
    case .allow:
      return original
    case .block(let reason, _, _):
      return redactedTag(for: reason)
    }
  }

  private static func redactedTag(for reason: AgentURLBlockReason) -> String {
    switch reason {
    case .embeddedCredentials:
      return "[blocked-url:embedded-credentials]"
    case .webStoreOrigin:
      return "[blocked-url:web-store]"
    case .passwordManagerVault:
      return "[blocked-url:password-manager]"
    case .controlPlaneLoopback:
      return "[blocked-url:loopback]"
    case .linkLocalOrMetadataIP:
      return "[blocked-url:link-local]"
    default:
      return "[blocked-url:invalid]"
    }
  }

  // MARK: - Scheme & Character Helpers

  private static func isDisallowedInvisibleOrControlScalar(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    // ASCII C0 control characters, DEL, and C1 controls.
    if v <= 0x1F || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
      return true
    }
    // Soft hyphen and Combining Grapheme Joiner.
    if v == 0x00AD || v == 0x034F {
      return true
    }
    // Zero-width characters, BiDi marks/overrides/isolates, and invisible format operators.
    if v == 0x061C
      || (v >= 0x200B && v <= 0x200F)
      || (v >= 0x202A && v <= 0x202E)
      || (v >= 0x2060 && v <= 0x206F)
      || (v >= 0xFE00 && v <= 0xFE0F)
      || v == 0xFEFF
    {
      return true
    }
    // Plane-14 Unicode Tags and Variation Selectors Supplement.
    if (v >= 0xE0000 && v <= 0xE007F) || (v >= 0xE0100 && v <= 0xE01EF) {
      return true
    }
    return false
  }

  private static func containsDisallowedControlOrInvisibleCharacter(_ text: String) -> Bool {
    text.unicodeScalars.contains(where: isDisallowedInvisibleOrControlScalar)
  }

  private static func hasLeadingOrTrailingWhitespace(_ text: String) -> Bool {
    guard let first = text.unicodeScalars.first, let last = text.unicodeScalars.last else {
      return false
    }
    return CharacterSet.whitespacesAndNewlines.contains(first)
      || CharacterSet.whitespacesAndNewlines.contains(last)
  }

  private static func trimASCIIWhitespace(_ text: String) -> String {
    var start = text.startIndex
    var end = text.endIndex
    while start < end, let scalar = text[start].unicodeScalars.first,
      text[start].unicodeScalars.count == 1,
      scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
    {
      start = text.index(after: start)
    }
    while end > start {
      let prev = text.index(before: end)
      if let scalar = text[prev].unicodeScalars.first,
        text[prev].unicodeScalars.count == 1,
        scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
      {
        end = prev
      } else {
        break
      }
    }
    return String(text[start..<end])
  }

  private static func extractStrictScheme(_ text: String) -> String? {
    var index = text.startIndex
    while index < text.endIndex {
      let ch = text[index]
      if ch == ":" {
        guard index > text.startIndex else { return nil }
        let candidate = String(text[..<index])
        guard isValidRFC3986Scheme(candidate) else { return nil }
        return candidate
      }
      if ch == "/" || ch == "?" || ch == "#" {
        return nil
      }
      index = text.index(after: index)
    }
    return nil
  }

  private static func extractSmuggledOrRawScheme(_ text: String) -> String? {
    var cleaned = ""
    for scalar in text.unicodeScalars {
      if scalar.value == 0x20 || isDisallowedInvisibleOrControlScalar(scalar)
        || CharacterSet.whitespacesAndNewlines.contains(scalar)
      {
        continue
      }
      if scalar == ":" {
        guard !cleaned.isEmpty, isValidRFC3986Scheme(cleaned) else { return nil }
        return cleaned.lowercased()
      }
      if scalar == "/" || scalar == "?" || scalar == "#" {
        return nil
      }
      cleaned.unicodeScalars.append(scalar)
      if cleaned.count > 64 {
        return nil
      }
    }
    return nil
  }

  private static func isValidRFC3986Scheme(_ scheme: String) -> Bool {
    guard let first = scheme.unicodeScalars.first, isASCIIAlpha(first) else {
      return false
    }
    return scheme.unicodeScalars.dropFirst().allSatisfy { scalar in
      isASCIIAlpha(scalar) || isASCIIDigit(scalar) || scalar == "+" || scalar == "-"
        || scalar == "."
    }
  }

  private static func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
    (scalar.value >= 0x41 && scalar.value <= 0x5A)
      || (scalar.value >= 0x61 && scalar.value <= 0x7A)
  }

  private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value >= 0x30 && scalar.value <= 0x39
  }

  private static func isStrictASCIIHost(_ rawHost: String, isIPv6: Bool) -> Bool {
    if rawHost.contains("%") {
      return false
    }
    if isIPv6 {
      return rawHost.unicodeScalars.allSatisfy { scalar in
        isASCIIAlpha(scalar) || isASCIIDigit(scalar) || scalar == ":" || scalar == "."
          || scalar == "[" || scalar == "]"
      }
    }
    return rawHost.unicodeScalars.allSatisfy { scalar in
      isASCIIAlpha(scalar) || isASCIIDigit(scalar) || scalar == "-" || scalar == "."
        || scalar == "_"
    }
  }

  /// The same address with its host in the form that is sent to name servers (`xn--…`), or `nil`
  /// if the host cannot be converted. Look-alike letters and digits become plain ones here, so the
  /// result has to pass every check again.
  private static func withASCIIHost(_ urlString: String) -> String? {
    guard let url = URL(string: urlString), let host = url.host,
      isStrictASCIIHost(host, isIPv6: false)
    else { return nil }
    return url.absoluteString
  }

  private static func sanitizeSchemeLabel(_ scheme: String) -> String {
    let allowed = scheme.lowercased().unicodeScalars.filter { scalar in
      isASCIIAlpha(scalar) || isASCIIDigit(scalar) || scalar == "+" || scalar == "-"
        || scalar == "."
    }
    let result = String(String.UnicodeScalarView(allowed.prefix(64)))
    return result.isEmpty ? "unknown" : result
  }

  private static func validateExplicitAuthorityPort(_ authority: Substring) -> String? {
    let portSlice: Substring?
    if authority.hasPrefix("[") {
      guard let closingBracket = authority.firstIndex(of: "]") else {
        return "Malformed IPv6 host literal."
      }
      let afterBracket = authority.index(after: closingBracket)
      if afterBracket == authority.endIndex {
        portSlice = nil
      } else if authority[afterBracket] == ":" {
        portSlice = authority[authority.index(after: afterBracket)...]
      } else {
        return "Unexpected characters after IPv6 host literal."
      }
    } else if let colonIndex = authority.firstIndex(of: ":") {
      let rest = authority[authority.index(after: colonIndex)...]
      if rest.contains(":") {
        return "Unbracketed IPv6 literal or duplicate port separator."
      }
      portSlice = rest
    } else {
      portSlice = nil
    }

    guard let portSlice else { return nil }
    // An empty port means the usual one, as in every browser.
    if portSlice.isEmpty { return nil }
    guard portSlice.unicodeScalars.allSatisfy(isASCIIDigit) else {
      return "URL port must contain only ASCII digits."
    }
    guard let parsed = Int(portSlice), (1...65535).contains(parsed) else {
      return "URL port must be between 1 and 65535."
    }
    return nil
  }

  // MARK: - Host, Origin & Binary IP Helpers

  private static func normalizeHost(_ rawHost: String) -> String {
    var host = rawHost.lowercased()
    while host.hasSuffix(".") {
      host.removeLast()
    }
    if host.hasPrefix("[") && host.hasSuffix("]") {
      host = String(host.dropFirst().dropLast())
    }
    return host
  }

  private static func normalizePath(_ rawPercentEncodedPath: String) -> String {
    let decoded = percentDecodeIterative(rawPercentEncodedPath)
    return resolveDotSegments(normalizeDecodedTextForPolicy(decoded))
  }

  /// The path as the browser reads it, and as a server may read it that decodes once more. An
  /// encoded `..` is resolved by some of them and not by others, so a block counts for each form.
  private static func possiblePaths(_ rawPercentEncodedPath: String) -> [String] {
    [normalizePath(rawPercentEncodedPath)]
      + percentDecodePasses(rawPercentEncodedPath).passes.map { pass in
        let plainDots = pass.lowercased().replacingOccurrences(of: "%2e", with: ".")
          .replacingOccurrences(of: "%5c", with: "/")
        let text = normalizeDecodedTextForPolicy(
          percentDecodeIterative(resolveDotSegments(plainDots)))
        return "/" + text.split { $0 == "/" || $0 == "\\" }.joined(separator: "/")
      }
  }

  private static func resolveDotSegments(_ path: String) -> String {
    var segments: [Substring] = []
    for part in path.split(whereSeparator: { $0 == "/" || $0 == "\\" }) where part != "." {
      if part == ".." {
        _ = segments.popLast()
      } else {
        segments.append(part)
      }
    }
    return "/" + segments.joined(separator: "/")
  }

  private static func hostMatchesDomain(_ host: String, domain: String) -> Bool {
    host == domain || host.hasSuffix("." + domain)
  }

  private static func pathHasPrefixSegment(_ normalizedPath: String, prefix: String) -> Bool {
    normalizedPath == prefix || normalizedPath.hasPrefix(prefix + "/")
  }

  private static func isWebStoreOrigin(host: String, normalizedPath: String) -> Bool {
    if hostMatchesDomain(host, domain: "chromewebstore.google.com") {
      return true
    }
    if host == "chrome.google.com" && pathHasPrefixSegment(normalizedPath, prefix: "/webstore") {
      return true
    }
    if host == "clients2.google.com"
      && pathHasPrefixSegment(normalizedPath, prefix: "/service/update2")
    {
      return true
    }
    if hostMatchesDomain(host, domain: "update.googleapis.com") {
      return true
    }
    if hostMatchesDomain(host, domain: "clients2.googleusercontent.com") {
      return true
    }
    if hostMatchesDomain(host, domain: "addons.mozilla.org") {
      return true
    }
    if hostMatchesDomain(host, domain: "microsoftedge.microsoft.com")
      && pathHasPrefixSegment(normalizedPath, prefix: "/addons")
    {
      return true
    }
    return false
  }

  private static func isPasswordManagerVault(host: String, normalizedPath: String) -> Bool {
    if passwordManagerExactOrSubdomainHosts.contains(where: { hostMatchesDomain(host, domain: $0) })
    {
      return true
    }
    if ["icloud.com", "icloud.com.cn"].contains(where: { hostMatchesDomain(host, domain: $0) })
      && pathHasPrefixSegment(normalizedPath, prefix: "/passwords")
    {
      return true
    }
    return false
  }

  private static func parseIPv6Bytes(_ host: String) -> [UInt8]? {
    guard !host.contains("%") else { return nil }
    var addr = in6_addr()
    let result = host.withCString { cStr in
      inet_pton(AF_INET6, cStr, &addr)
    }
    guard result == 1 else { return nil }
    return withUnsafeBytes(of: &addr) { Array($0) }
  }

  private static func extractEmbeddedIPv4(from ipv6Bytes: [UInt8]) -> UInt32? {
    guard ipv6Bytes.count == 16 else { return nil }

    let first8Zero = ipv6Bytes[0..<8].allSatisfy { $0 == 0 }
    let first10Zero = first8Zero && ipv6Bytes[8] == 0 && ipv6Bytes[9] == 0
    let first12Zero = first10Zero && ipv6Bytes[10] == 0 && ipv6Bytes[11] == 0

    // ::ffff:0:0/96 (IPv4-mapped IPv6)
    let isIPv4Mapped = first10Zero && ipv6Bytes[10] == 0xFF && ipv6Bytes[11] == 0xFF
    // ::ffff:0:0:0/96 (SIIT IPv4-translated IPv6)
    let isIPv4Translated =
      first8Zero && ipv6Bytes[8] == 0xFF && ipv6Bytes[9] == 0xFF && ipv6Bytes[10] == 0
      && ipv6Bytes[11] == 0
    // ::/96 (deprecated IPv4-compatible IPv6, excluding :: and ::1)
    let isIPv4Compatible =
      first12Zero && ipv6Bytes != ipv6UnspecifiedBytes && ipv6Bytes != ipv6LoopbackBytes
    // 64:ff9b::/96 (NAT64 well-known prefix)
    let isNAT64WellKnown =
      ipv6Bytes[0] == 0x00 && ipv6Bytes[1] == 0x64 && ipv6Bytes[2] == 0xFF
      && ipv6Bytes[3] == 0x9B && ipv6Bytes[4..<12].allSatisfy { $0 == 0 }
    // 64:ff9b:1::/48 (NAT64 local-use prefix, RFC 8215)
    let isNAT64Local =
      ipv6Bytes[0] == 0x00 && ipv6Bytes[1] == 0x64 && ipv6Bytes[2] == 0xFF
      && ipv6Bytes[3] == 0x9B && ipv6Bytes[4] == 0x00 && ipv6Bytes[5] == 0x01
    // 2002::/16 (6to4, RFC 3056) embeds IPv4 in bytes 2..5.
    if ipv6Bytes[0] == 0x20 && ipv6Bytes[1] == 0x02 {
      return (UInt32(ipv6Bytes[2]) << 24)
        | (UInt32(ipv6Bytes[3]) << 16)
        | (UInt32(ipv6Bytes[4]) << 8)
        | UInt32(ipv6Bytes[5])
    }
    // 2001::/32 (Teredo, RFC 4380) embeds obfuscated IPv4 in bytes 12..15 XOR 0xFF.
    if ipv6Bytes[0] == 0x20 && ipv6Bytes[1] == 0x01
      && ipv6Bytes[2] == 0x00 && ipv6Bytes[3] == 0x00
    {
      return (UInt32(ipv6Bytes[12] ^ 0xFF) << 24)
        | (UInt32(ipv6Bytes[13] ^ 0xFF) << 16)
        | (UInt32(ipv6Bytes[14] ^ 0xFF) << 8)
        | UInt32(ipv6Bytes[15] ^ 0xFF)
    }

    guard
      isIPv4Mapped || isIPv4Translated || isIPv4Compatible
        || isNAT64WellKnown || isNAT64Local
    else {
      return nil
    }

    return (UInt32(ipv6Bytes[12]) << 24)
      | (UInt32(ipv6Bytes[13]) << 16)
      | (UInt32(ipv6Bytes[14]) << 8)
      | UInt32(ipv6Bytes[15])
  }

  private static let alibabaMetadataIPv4: UInt32 = 0x6464_64C8  // 100.100.100.200

  private static func isLinkLocalIPv4(_ ipv4: UInt32) -> Bool {
    (ipv4 & 0xFFFF_0000) == 0xA9FE_0000 || ipv4 == alibabaMetadataIPv4
  }

  private static func isLoopbackOrUnspecifiedIPv4(_ ipv4: UInt32) -> Bool {
    let firstOctet = ipv4 & 0xFF00_0000
    return firstOctet == 0x7F00_0000 || firstOctet == 0x0000_0000
  }

  private static func isLinkLocalOrMetadataHost(
    _ normalizedHost: String,
    ipv6Bytes: [UInt8]?
  ) -> Bool {
    if hostMatchesDomain(normalizedHost, domain: "metadata.google.internal")
      || hostMatchesDomain(normalizedHost, domain: "metadata.goog")
    {
      return true
    }

    if let ipv4 = numberOfHost(normalizedHost), isLinkLocalIPv4(ipv4) {
      return true
    }

    if let ipv6Bytes, ipv6Bytes.count == 16 {
      // Link-local fe80::/10
      if ipv6Bytes[0] == 0xFE && (ipv6Bytes[1] & 0xC0) == 0x80 {
        return true
      }
      // AWS IMDSv2 IPv6 endpoint fd00:ec2::254
      if ipv6Bytes == awsIMDSv2IPv6Bytes {
        return true
      }
      // Embedded IPv4 in ::ffff:0:0/96, ::ffff:0:0:0/96, ::/96, or 64:ff9b::/96
      if let embeddedIPv4 = extractEmbeddedIPv4(from: ipv6Bytes), isLinkLocalIPv4(embeddedIPv4) {
        return true
      }
    }

    return false
  }

  private static func parseIPv4Address(_ host: String) -> UInt32? {
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    guard !parts.isEmpty, parts.count <= 4 else { return nil }

    var values: [UInt64] = []
    values.reserveCapacity(parts.count)
    for part in parts {
      guard !part.isEmpty else { return nil }
      let parsed: UInt64?
      if part.hasPrefix("0x") {
        parsed = part.count == 2 ? 0 : UInt64(part.dropFirst(2), radix: 16)
      } else if part.count > 1 && part.hasPrefix("0") {
        parsed = UInt64(part.dropFirst(), radix: 8)
      } else {
        parsed = UInt64(part, radix: 10)
      }
      guard let value = parsed else { return nil }
      values.append(value)
    }

    switch values.count {
    case 1:
      guard values[0] <= UInt64(UInt32.max) else { return nil }
      return UInt32(values[0])
    case 2:
      guard values[0] <= 0xFF, values[1] <= 0xFF_FFFF else { return nil }
      return UInt32((values[0] << 24) | values[1])
    case 3:
      guard values[0] <= 0xFF, values[1] <= 0xFF, values[2] <= 0xFFFF else { return nil }
      return UInt32((values[0] << 24) | (values[1] << 16) | values[2])
    case 4:
      guard values.allSatisfy({ $0 <= 0xFF }) else { return nil }
      return UInt32((values[0] << 24) | (values[1] << 16) | (values[2] << 8) | values[3])
    default:
      return nil
    }
  }

  /// The number a host stands for: written alone, or inside a name as in `127.0.0.1.nip.example`
  /// and `app-192-168-1-1.nip.example`, which some name servers answer with that number.
  private static func numberOfHost(_ host: String) -> UInt32? {
    if let ipv4 = parseIPv4Address(host) { return ipv4 }
    let labels = host.split { ".-".contains($0) }.map(String.init)
    guard labels.count > 4 else { return nil }
    return (0...(labels.count - 4)).lazy.map { labels[$0..<($0 + 4)] }
      .filter { $0.allSatisfy { UInt8($0) != nil } }
      .compactMap { parseIPv4Address($0.joined(separator: ".")) }
      .first { isLoopbackOrUnspecifiedIPv4($0) || isPrivateLANIPv4($0) || isLinkLocalIPv4($0) }
  }

  private static func isUnspecifiedIPv4(_ ipv4: UInt32) -> Bool {
    (ipv4 & 0xFF00_0000) == 0x0000_0000
  }

  private static func isPrivateLANIPv4(_ ipv4: UInt32) -> Bool {
    let b0 = (ipv4 >> 24) & 0xFF
    let b1 = (ipv4 >> 16) & 0xFF
    if b0 == 10 { return true }  // 10.0.0.0/8
    if b0 == 172 && (16...31).contains(b1) { return true }  // 172.16.0.0/12
    if b0 == 192 && b1 == 168 { return true }  // 192.168.0.0/16
    if b0 == 100 && (64...127).contains(b1) { return true }  // 100.64.0.0/10 (CGNAT)
    return false
  }

  private static func isUnspecifiedHost(_ normalizedHost: String, ipv6Bytes: [UInt8]?) -> Bool {
    if let ipv4 = parseIPv4Address(normalizedHost), isUnspecifiedIPv4(ipv4) {
      return true
    }
    if let ipv6Bytes, ipv6Bytes.count == 16 {
      if ipv6Bytes == ipv6UnspecifiedBytes {
        return true
      }
      if let embeddedIPv4 = extractEmbeddedIPv4(from: ipv6Bytes), isUnspecifiedIPv4(embeddedIPv4) {
        return true
      }
    }
    return false
  }

  private static func isPrivateLANHost(_ normalizedHost: String, ipv6Bytes: [UInt8]?) -> Bool {
    if privateLANDomainSuffixes.contains(where: { hostMatchesDomain(normalizedHost, domain: $0) }) {
      return true
    }
    if let ipv4 = numberOfHost(normalizedHost) { return isPrivateLANIPv4(ipv4) }
    // A name without a dot is only known in the local network.
    if ipv6Bytes == nil && !normalizedHost.contains(".") { return true }
    if let ipv6Bytes, ipv6Bytes.count == 16 {
      // IPv6 Unique Local Addresses fc00::/7 (excluding fd00:ec2::254 caught as metadata above).
      if (ipv6Bytes[0] & 0xFE) == 0xFC {
        return true
      }
      if let embeddedIPv4 = extractEmbeddedIPv4(from: ipv6Bytes), isPrivateLANIPv4(embeddedIPv4) {
        return true
      }
    }
    return false
  }

  private static func isLoopbackHost(_ normalizedHost: String, ipv6Bytes: [UInt8]?) -> Bool {
    if normalizedHost == "localhost" || normalizedHost.hasSuffix(".localhost") {
      return true
    }

    if let ipv4 = numberOfHost(normalizedHost), isLoopbackOrUnspecifiedIPv4(ipv4) {
      return true
    }

    if let ipv6Bytes, ipv6Bytes.count == 16 {
      if ipv6Bytes == ipv6LoopbackBytes || ipv6Bytes == ipv6UnspecifiedBytes {
        return true
      }
      if let embeddedIPv4 = extractEmbeddedIPv4(from: ipv6Bytes),
        isLoopbackOrUnspecifiedIPv4(embeddedIPv4)
      {
        return true
      }
    }

    return false
  }
}
