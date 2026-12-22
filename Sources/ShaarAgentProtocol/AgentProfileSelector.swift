// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

public struct AgentConnectedAccountCandidate: Codable, Equatable, Sendable {
  public let provider: String
  public let email: String
  public let displayName: String?

  public init(provider: String, email: String, displayName: String? = nil) {
    self.provider = provider
    self.email = email
    self.displayName = displayName
  }
}

public struct AgentProfileCandidate: Codable, Equatable, Sendable {
  public let id: UUID
  public let name: String
  public let accounts: [AgentConnectedAccountCandidate]
  public let isPrivate: Bool
  public let agentEnabled: Bool

  public init(
    id: UUID,
    name: String,
    accounts: [AgentConnectedAccountCandidate] = [],
    isPrivate: Bool = false,
    agentEnabled: Bool = true
  ) {
    self.id = id
    self.name = name
    self.accounts = accounts
    self.isPrivate = isPrivate
    self.agentEnabled = agentEnabled
  }
}

/// Structured non-resolved outcome of profile selection.
///
/// For wire responses, use `wireError` so disabled and unknown profiles return the exact same
/// error code, message, hint, and exit code, preventing local profile/email enumeration.
public enum AgentProfileSelectionError: Error, Equatable, Sendable {
  case profileDisabled(AgentProfileCandidate)
  case notFound(selector: String)
  case ambiguous(selector: String, candidates: [AgentProfileCandidate])
  case privateRefused(selector: String)
  case invalidSelector(reason: String)
  case emptySelector

  /// Shared anti-enumeration wire error returned identically for both disabled and missing profiles.
  public static let profileUnavailableWireError = AgentRPCError(
    code: .profileNotFound,
    message: "Profile not found or AI agent control is not enabled for it.",
    retryable: false,
    hint:
      "Enable AI Agent Control for the profile in Shaar Settings or run 'shaar profiles' to list available profiles."
  )

  /// Maps this internal selection failure to a wire-safe `AgentRPCError`.
  ///
  /// `.profileDisabled`, `.privateRefused`, and `.notFound` all return `profileUnavailableWireError`
  /// without echoing the raw selector so callers cannot probe whether a profile, UUID, or email exists.
  public var wireError: AgentRPCError {
    switch self {
    case .profileDisabled, .privateRefused, .notFound:
      return Self.profileUnavailableWireError
    case .ambiguous:
      return AgentRPCError(
        code: .profileAmbiguous,
        message: "Profile selector matches multiple profiles.",
        retryable: false,
        hint: "Pass a specific profile UUID or exact profile name from 'shaar profiles'."
      )
    case .invalidSelector:
      return AgentRPCError(
        code: .invalidArgument,
        message: "Invalid profile selector.",
        retryable: false
      )
    case .emptySelector:
      return AgentRPCError(
        code: .profileRequired,
        message: "A profile selector is required for this command.",
        retryable: false,
        hint: "Pass --profile <name-or-id> or run 'shaar profiles'."
      )
    }
  }
}

public enum AgentProfileResolution: Equatable, Sendable {
  case resolved(AgentProfileCandidate)
  case profileDisabled(AgentProfileCandidate)
  case notFound(selector: String)
  case ambiguous(selector: String, candidates: [AgentProfileCandidate])
  case privateRefused(selector: String)
  case invalidSelector(reason: String)
  case emptySelector

  /// Returns the structured selection error when this resolution is not `.resolved`.
  public var selectionError: AgentProfileSelectionError? {
    switch self {
    case .resolved:
      return nil
    case .profileDisabled(let candidate):
      return .profileDisabled(candidate)
    case .notFound(let selector):
      return .notFound(selector: selector)
    case .ambiguous(let selector, let candidates):
      return .ambiguous(selector: selector, candidates: candidates)
    case .privateRefused(let selector):
      return .privateRefused(selector: selector)
    case .invalidSelector(let reason):
      return .invalidSelector(reason: reason)
    case .emptySelector:
      return .emptySelector
    }
  }

  /// Returns the anti-enumeration wire error when this resolution is not `.resolved`.
  public var wireError: AgentRPCError? {
    selectionError?.wireError
  }
}

public struct AgentProfileSelector: Sendable {
  public static let maxSelectorUTF8Bytes = 512
  private static let maxEchoedSelectorScalars = 128

  /// Resolves a profile selector exclusively across eligible (`!isPrivate && agentEnabled`)
  /// profiles so disabled and private profiles never leak existence via error code, ambiguity,
  /// confusable collisions, or lookup timing.
  ///
  /// Set `allowEmailMatching: false` for silent `--no-prompt` probes on unapproved peers so
  /// unapproved callers cannot use email matching as an oracle.
  public static func resolve(
    _ rawSelector: String?,
    in profiles: [AgentProfileCandidate],
    allowEmailMatching: Bool = true
  ) -> AgentProfileResolution {
    guard let rawSelector else {
      return .emptySelector
    }

    if let reason = invalidSelectorReason(rawSelector) {
      return .invalidSelector(reason: reason)
    }

    // Normalize the incoming selector once after validating byte bounds and controls.
    let sanitized = sanitizeSelector(rawSelector)
    guard !sanitized.isEmpty else {
      return .emptySelector
    }

    let echoed = echoedSelector(sanitized)

    // Pre-filter disabled and private profiles upfront so they never participate in lookups,
    // ambiguity checks, or confusable collisions and never leak existence.
    let eligibleProfiles = profiles.filter { !$0.isPrivate && $0.agentEnabled }

    // 1. Exact UUID match (case-insensitive via UUID(uuidString:), canonical uppercase).
    // Syntactic UUID selectors terminate here and never fall through to name decoys.
    if let parsedUUID = UUID(uuidString: sanitized) {
      let canonicalUUID = parsedUUID.uuidString
      let uuidMatches = eligibleProfiles.filter { $0.id.uuidString == canonicalUUID }
      if uuidMatches.isEmpty {
        return .notFound(selector: echoed)
      }
      if uuidMatches.count > 1 {
        return .ambiguous(selector: echoed, candidates: uuidMatches)
      }
      return .resolved(uuidMatches[0])
    }

    // 2. Exact <provider>:<email> match (both trimmed and lowercased).
    // Syntactic provider:email selectors terminate here and never fall through to name decoys.
    if let colonIndex = sanitized.firstIndex(of: ":") {
      let provider =
        sanitized[..<colonIndex]
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
      let email =
        sanitized[sanitized.index(after: colonIndex)...]
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
      if isSyntacticProviderToken(provider) && isSyntacticEmail(email) {
        guard allowEmailMatching else {
          return .notFound(selector: echoed)
        }
        let providerEmailMatches = eligibleProfiles.filter { profile in
          profile.accounts.contains { account in
            normalizedProvider(account.provider) == provider
              && normalizedEmail(account.email) == email
          }
        }
        if providerEmailMatches.count > 1 {
          return .ambiguous(selector: echoed, candidates: providerEmailMatches)
        }
        if providerEmailMatches.count == 1 {
          let matched = providerEmailMatches[0]
          let collisions = findConfusableProviderEmailCollisions(
            provider: provider,
            email: email,
            excluding: matched.id,
            in: eligibleProfiles
          )
          if !collisions.isEmpty {
            return .ambiguous(selector: echoed, candidates: [matched] + collisions)
          }
          return .resolved(matched)
        }
        return .notFound(selector: echoed)
      }
    }

    // 3. Exact connected account email match (requires syntactic email with local@domain).
    let targetEmail = sanitized.lowercased()
    if isSyntacticEmail(targetEmail) {
      if allowEmailMatching {
        let emailMatches = eligibleProfiles.filter { profile in
          profile.accounts.contains { account in
            normalizedEmail(account.email) == targetEmail
          }
        }
        if emailMatches.count > 1 {
          return .ambiguous(selector: echoed, candidates: emailMatches)
        }
        if emailMatches.count == 1 {
          let matched = emailMatches[0]
          let collisions = findConfusableEmailCollisions(
            email: targetEmail,
            excluding: matched.id,
            in: eligibleProfiles
          )
          if !collisions.isEmpty {
            return .ambiguous(selector: echoed, candidates: [matched] + collisions)
          }
          return .resolved(matched)
        }
      }
    }

    // 4. Exact trimmed NFKC name match: case-sensitive first across eligible profiles,
    // then Unicode case-folded across eligible profiles, with confusable collision detection.
    let targetName = collapseWhitespace(sanitized)
    if !targetName.isEmpty {
      let caseSensitive = eligibleProfiles.filter { profile in
        normalizedComparableName(profile.name) == targetName
      }
      if caseSensitive.count > 1 {
        return .ambiguous(selector: echoed, candidates: caseSensitive)
      }
      if caseSensitive.count == 1 {
        let matched = caseSensitive[0]
        let collisions = findNameAndEmailCollisions(
          for: matched,
          in: eligibleProfiles,
          includeSameScriptCaseVariants: false,
          allowEmailMatching: allowEmailMatching
        )
        if !collisions.isEmpty {
          return .ambiguous(selector: echoed, candidates: [matched] + collisions)
        }
        return .resolved(matched)
      }

      let foldedTargetName = caseFold(targetName)
      let caseInsensitive = eligibleProfiles.filter { profile in
        caseFold(normalizedComparableName(profile.name)) == foldedTargetName
      }
      if caseInsensitive.count > 1 {
        return .ambiguous(selector: echoed, candidates: caseInsensitive)
      }
      if caseInsensitive.count == 1 {
        let matched = caseInsensitive[0]
        let collisions = findNameAndEmailCollisions(
          for: matched,
          in: eligibleProfiles,
          includeSameScriptCaseVariants: true,
          allowEmailMatching: allowEmailMatching
        )
        if !collisions.isEmpty {
          return .ambiguous(selector: echoed, candidates: [matched] + collisions)
        }
        return .resolved(matched)
      }
    }

    return .notFound(selector: echoed)
  }

  public static func canonicalUUIDString(_ raw: String) -> String? {
    let cleaned = sanitizeSelector(raw)
    guard !cleaned.isEmpty, let parsed = UUID(uuidString: cleaned) else {
      return nil
    }
    return parsed.uuidString
  }

  public static func normalizedEmail(_ raw: String) -> String {
    sanitizeSelector(raw).lowercased()
  }

  public static func normalizedComparableName(_ raw: String) -> String {
    let stripped = stripIgnorableScalars(raw)
    let compatibility = stripped.precomposedStringWithCompatibilityMapping
    return collapseWhitespace(compatibility)
  }

  private static func invalidSelectorReason(_ raw: String) -> String? {
    if raw.utf8.count > maxSelectorUTF8Bytes {
      return "selector exceeds maximum length of \(maxSelectorUTF8Bytes) UTF-8 bytes"
    }
    for scalar in raw.unicodeScalars {
      if scalar.value == 0x0000 {
        return "selector contains NUL character"
      }
      if scalar.properties.generalCategory == .control {
        return "selector contains control character"
      }
      if scalar.value == 0x2028 || scalar.value == 0x2029 {
        return "selector contains line or paragraph separator"
      }
      if scalar.value == 0x061C
        || scalar.value == 0x200E
        || scalar.value == 0x200F
        || (0x202A...0x202E).contains(scalar.value)
        || (0x2066...0x2069).contains(scalar.value)
      {
        return "selector contains bidirectional mark, override, or isolate control"
      }
    }
    return nil
  }

  private static func isSyntacticProviderToken(_ provider: String) -> Bool {
    guard !provider.isEmpty else {
      return false
    }
    return !provider.unicodeScalars.contains { $0.properties.isWhitespace }
  }

  private static func isSyntacticEmail(_ email: String) -> Bool {
    guard !email.isEmpty,
      !email.unicodeScalars.contains(where: { $0.properties.isWhitespace }),
      let atIndex = email.firstIndex(of: "@")
    else {
      return false
    }
    let localPart = email[..<atIndex]
    let domainPart = email[email.index(after: atIndex)...]
    return !localPart.isEmpty && !domainPart.isEmpty
  }

  private static func normalizedProvider(_ raw: String) -> String {
    sanitizeSelector(raw).lowercased()
  }

  private static func sanitizeSelector(_ raw: String) -> String {
    let stripped = stripIgnorableScalars(raw)
    let compatibility = stripped.precomposedStringWithCompatibilityMapping
    let postStripped = stripIgnorableScalars(compatibility)
    return postStripped.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func stripIgnorableScalars(_ raw: String) -> String {
    var filtered = String.UnicodeScalarView()
    filtered.reserveCapacity(raw.unicodeScalars.count)
    for scalar in raw.unicodeScalars {
      if shouldStripScalar(scalar) {
        continue
      }
      filtered.append(scalar)
    }
    return String(filtered)
  }

  private static func collapseWhitespace(_ input: String) -> String {
    var result = ""
    result.reserveCapacity(input.count)
    var pendingSpace = false

    for scalar in input.unicodeScalars {
      if scalar.properties.isWhitespace {
        if !result.isEmpty {
          pendingSpace = true
        }
        continue
      }
      if shouldStripScalar(scalar) {
        continue
      }
      if pendingSpace {
        result.append(" ")
        pendingSpace = false
      }
      result.unicodeScalars.append(scalar)
    }

    return result
  }

  private static func shouldStripScalar(_ scalar: Unicode.Scalar) -> Bool {
    if scalar.properties.isWhitespace {
      return false
    }
    if scalar.value == 0x2800 || scalar.value == 0x1D159 {
      return true
    }
    let category = scalar.properties.generalCategory
    return category == .format
      || category == .control
      || category == .privateUse
      || scalar.properties.isDefaultIgnorableCodePoint
  }

  private static func caseFold(_ input: String) -> String {
    input.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
  }

  private static func findConfusableProviderEmailCollisions(
    provider: String,
    email: String,
    excluding matchedID: UUID,
    in regularProfiles: [AgentProfileCandidate]
  ) -> [AgentProfileCandidate] {
    let providerSkeleton = confusableSkeleton(provider)
    let emailSkeleton = confusableSkeleton(email)
    return regularProfiles.filter { other in
      guard other.id != matchedID else {
        return false
      }
      return other.accounts.contains { account in
        confusableSkeleton(account.provider) == providerSkeleton
          && confusableSkeleton(account.email) == emailSkeleton
      }
    }
  }

  private static func findConfusableEmailCollisions(
    email: String,
    excluding matchedID: UUID,
    in regularProfiles: [AgentProfileCandidate]
  ) -> [AgentProfileCandidate] {
    let emailSkeleton = confusableSkeleton(email)
    return regularProfiles.filter { other in
      guard other.id != matchedID else {
        return false
      }
      return other.accounts.contains { account in
        confusableSkeleton(account.email) == emailSkeleton
      }
    }
  }

  private static func findNameAndEmailCollisions(
    for matched: AgentProfileCandidate,
    in regularProfiles: [AgentProfileCandidate],
    includeSameScriptCaseVariants: Bool,
    allowEmailMatching: Bool
  ) -> [AgentProfileCandidate] {
    let matchedFolded = caseFold(normalizedComparableName(matched.name))
    let matchedSkeleton = confusableSkeleton(matched.name)
    return regularProfiles.filter { other in
      guard other.id != matched.id else {
        return false
      }
      let otherNameSkeleton = confusableSkeleton(other.name)
      if otherNameSkeleton == matchedSkeleton {
        if includeSameScriptCaseVariants {
          return true
        }
        let otherFolded = caseFold(normalizedComparableName(other.name))
        if otherFolded != matchedFolded {
          return true
        }
      }
      guard allowEmailMatching else {
        return false
      }
      return other.accounts.contains { account in
        confusableSkeleton(account.email) == matchedSkeleton
      }
    }
  }

  private static func confusableSkeleton(_ raw: String) -> String {
    // Map confusables before NFKC, after NFKC (before caseFold), and again after caseFold +
    // canonical decomposition and `.nonspacingMark` stripping so Turkish `İ` (`U+0130` ->
    // `i\u{0307}` -> `i`), combining diacritics, and NFKC/case-folded lookalikes all fold
    // accurately to their base Latin skeleton.
    let stripped = stripIgnorableScalars(raw)
    let preMapped = mapConfusables(stripped)
    let comparable = normalizedComparableName(preMapped)
    let postNFKC = mapConfusables(comparable)
    let folded = caseFold(postNFKC)
    let decomposed = folded.decomposedStringWithCanonicalMapping
    let withoutMarks = stripNonspacingMarks(decomposed)
    let postMapped = mapConfusables(withoutMarks)
    return stripNonspacingMarks(caseFold(postMapped).decomposedStringWithCanonicalMapping)
  }

  private static func stripNonspacingMarks(_ input: String) -> String {
    var filtered = String.UnicodeScalarView()
    filtered.reserveCapacity(input.unicodeScalars.count)
    for scalar in input.unicodeScalars {
      if scalar.properties.generalCategory == .nonspacingMark {
        continue
      }
      filtered.append(scalar)
    }
    return String(filtered)
  }

  private static func mapConfusables(_ input: String) -> String {
    var mapped = String.UnicodeScalarView()
    mapped.reserveCapacity(input.unicodeScalars.count)
    for scalar in input.unicodeScalars {
      mapped.append(confusableMap[scalar] ?? scalar)
    }
    return String(mapped)
  }

  static let confusableMap: [Unicode.Scalar: Unicode.Scalar] = [
    // Cyrillic lowercase lookalikes
    "\u{0430}": "a",
    "\u{0435}": "e",
    "\u{043A}": "k",
    "\u{043E}": "o",
    "\u{0440}": "p",
    "\u{0441}": "c",
    "\u{0445}": "x",
    "\u{0443}": "y",
    "\u{0455}": "s",
    "\u{0456}": "i",
    "\u{0458}": "j",
    "\u{0475}": "v",
    "\u{04AF}": "y",
    "\u{04BB}": "h",
    "\u{04CF}": "l",
    "\u{0501}": "d",
    "\u{051B}": "q",
    "\u{051D}": "w",
    // Cyrillic uppercase lookalikes
    "\u{0405}": "S",
    "\u{0406}": "I",
    "\u{0408}": "J",
    "\u{0410}": "A",
    "\u{0412}": "B",
    "\u{0415}": "E",
    "\u{041A}": "K",
    "\u{041C}": "M",
    "\u{041D}": "H",
    "\u{041E}": "O",
    "\u{0420}": "P",
    "\u{0421}": "C",
    "\u{0422}": "T",
    "\u{0423}": "Y",
    "\u{0425}": "X",
    "\u{0474}": "V",
    "\u{04AE}": "Y",
    "\u{04BA}": "H",
    "\u{04C0}": "I",
    "\u{0500}": "D",
    "\u{051A}": "Q",
    "\u{051C}": "W",
    // Greek lowercase lookalikes
    "\u{03B1}": "a",
    "\u{03B7}": "n",
    "\u{03B9}": "i",
    "\u{03BA}": "k",
    "\u{03BD}": "v",
    "\u{03BF}": "o",
    "\u{03C1}": "p",
    "\u{03C2}": "c",
    "\u{03C4}": "t",
    "\u{03C5}": "u",
    "\u{03C7}": "x",
    "\u{03C9}": "w",
    "\u{03F2}": "c",
    "\u{03F3}": "j",
    // Greek uppercase lookalikes
    "\u{037F}": "J",
    "\u{0391}": "A",
    "\u{0392}": "B",
    "\u{0395}": "E",
    "\u{0396}": "Z",
    "\u{0397}": "H",
    "\u{0399}": "I",
    "\u{039A}": "K",
    "\u{039C}": "M",
    "\u{039D}": "N",
    "\u{039F}": "O",
    "\u{03A1}": "P",
    "\u{03A4}": "T",
    "\u{03A5}": "Y",
    "\u{03A7}": "X",
    "\u{03F9}": "C",
    // Latin dotless / IPA / small capital lookalikes
    "\u{0131}": "i",
    "\u{0251}": "a",
    "\u{0261}": "g",
    "\u{1D00}": "a",
    "\u{0299}": "b",
    "\u{1D04}": "c",
    "\u{1D05}": "d",
    "\u{1D07}": "e",
    "\u{0262}": "g",
    "\u{029C}": "h",
    "\u{026A}": "i",
    "\u{1D0A}": "j",
    "\u{1D0B}": "k",
    "\u{029F}": "l",
    "\u{1D0D}": "m",
    "\u{0274}": "n",
    "\u{1D0F}": "o",
    "\u{1D18}": "p",
    "\u{0280}": "r",
    "\u{A731}": "s",
    "\u{1D1B}": "t",
    "\u{1D1C}": "u",
    "\u{1D20}": "v",
    "\u{1D21}": "w",
    "\u{028F}": "y",
    "\u{1D22}": "z",
    // Armenian lookalikes
    "\u{054F}": "S",
    "\u{0555}": "O",
    "\u{0570}": "h",
    "\u{0578}": "n",
    "\u{057D}": "u",
    "\u{0580}": "r",
    "\u{0585}": "o",
  ]

  private static func echoedSelector(_ sanitized: String) -> String {
    let scalars = sanitized.unicodeScalars
    guard scalars.count > maxEchoedSelectorScalars else {
      return sanitized
    }
    return String(scalars.prefix(maxEchoedSelectorScalars))
  }
}
