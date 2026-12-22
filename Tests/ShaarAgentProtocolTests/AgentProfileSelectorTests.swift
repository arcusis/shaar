// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

private func makeProfile(
  id: UUID = UUID(),
  name: String,
  accounts: [AgentConnectedAccountCandidate] = [],
  isPrivate: Bool = false,
  agentEnabled: Bool = true
) -> AgentProfileCandidate {
  AgentProfileCandidate(
    id: id,
    name: name,
    accounts: accounts,
    isPrivate: isPrivate,
    agentEnabled: agentEnabled
  )
}

@Test func resolvesByUUIDUpperLowerAndMixedCase() throws {
  let id = try #require(UUID(uuidString: "550E8400-E29B-41D4-A716-446655440000"))
  let work = makeProfile(id: id, name: "Work")
  let personal = makeProfile(name: "Personal")
  let profiles = [personal, work]

  #expect(
    AgentProfileSelector.resolve("550E8400-E29B-41D4-A716-446655440000", in: profiles)
      == .resolved(work)
  )
  #expect(
    AgentProfileSelector.resolve("550e8400-e29b-41d4-a716-446655440000", in: profiles)
      == .resolved(work)
  )
  #expect(
    AgentProfileSelector.resolve("  550e8400-E29b-41d4-a716-446655440000\u{200B}  ", in: profiles)
      == .resolved(work)
  )
  #expect(
    AgentProfileSelector.canonicalUUIDString("  550e8400-e29b-41d4-a716-446655440000\u{FEFF} ")
      == "550E8400-E29B-41D4-A716-446655440000"
  )
  #expect(AgentProfileSelector.canonicalUUIDString("not-a-uuid") == nil)
  #expect(AgentProfileSelector.canonicalUUIDString("   ") == nil)
}

@Test func resolvesByProviderAndEmail() {
  let work = makeProfile(
    name: "Work",
    accounts: [
      AgentConnectedAccountCandidate(provider: "Google", email: "Alice@Example.COM"),
      AgentConnectedAccountCandidate(provider: "GitHub", email: "alice-dev@example.com"),
    ]
  )
  let personal = makeProfile(
    name: "Personal",
    accounts: [
      AgentConnectedAccountCandidate(provider: "Apple", email: "alice@example.com")
    ]
  )
  let profiles = [work, personal]

  #expect(
    AgentProfileSelector.resolve("google:alice@example.com", in: profiles) == .resolved(work)
  )
  #expect(
    AgentProfileSelector.resolve("  GOOGLE : ALICE@EXAMPLE.COM  ", in: profiles) == .resolved(work)
  )
  #expect(
    AgentProfileSelector.resolve("apple:alice@example.com", in: profiles) == .resolved(personal)
  )
  // Bare email is ambiguous across work and personal because both have alice@example.com.
  #expect(
    AgentProfileSelector.resolve("alice@example.com", in: profiles)
      == .ambiguous(selector: "alice@example.com", candidates: [work, personal])
  )
}

@Test func resolvesByEmailWithWhitespaceCaseAndInvisibleCharacters() {
  let work = makeProfile(
    name: "Work",
    accounts: [
      AgentConnectedAccountCandidate(
        provider: "google",
        email: "  Alice@Example.COM ",
        displayName: "Alice"
      )
    ]
  )
  let personal = makeProfile(
    name: "Personal",
    accounts: [
      AgentConnectedAccountCandidate(provider: "google", email: "bob@example.org")
    ]
  )

  #expect(
    AgentProfileSelector.resolve("  ALICE@example.com\u{200B} ", in: [work, personal])
      == .resolved(work)
  )
  #expect(
    AgentProfileSelector.normalizedEmail("\u{FEFF}  Alice@Example.COM\u{202E} ")
      == "alice@example.com"
  )
}

@Test func sameEmailAcrossTwoProfilesReturnsAmbiguous() {
  let first = makeProfile(
    name: "Primary",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "shared@example.com")]
  )
  let second = makeProfile(
    name: "Secondary",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "SHARED@example.com")]
  )

  #expect(
    AgentProfileSelector.resolve("shared@example.com", in: [first, second])
      == .ambiguous(selector: "shared@example.com", candidates: [first, second])
  )
  #expect(
    AgentProfileSelector.resolve("google:shared@example.com", in: [first, second])
      == .ambiguous(selector: "google:shared@example.com", candidates: [first, second])
  )
}

@Test func caseSensitiveNameDisambiguatesWhileCaseInsensitiveDetectsAmbiguity() {
  let upperWork = makeProfile(name: "Work")
  let lowerWork = makeProfile(name: "work")
  let profiles = [upperWork, lowerWork]

  #expect(AgentProfileSelector.resolve("Work", in: profiles) == .resolved(upperWork))
  #expect(AgentProfileSelector.resolve("work", in: profiles) == .resolved(lowerWork))
  #expect(
    AgentProfileSelector.resolve("WORK", in: profiles)
      == .ambiguous(selector: "WORK", candidates: [upperWork, lowerWork])
  )

  // When only one profile exists, case-insensitive fallback resolves uniquely.
  #expect(AgentProfileSelector.resolve("WORK", in: [upperWork]) == .resolved(upperWork))
}

@Test func zeroWidthBiDiBraillePrivateUseAndNFKCSpoofingCollidesAsAmbiguous() {
  let clean = makeProfile(name: "Work")
  let zeroWidthSpoof = makeProfile(name: "Work\u{200B}")
  let bidiSpoof = makeProfile(name: "\u{202E}Work\u{FEFF}")
  let fullwidthSpoof = makeProfile(name: "\u{FF37}\u{FF4F}\u{FF52}\u{FF4B}")
  let brailleSpoof = makeProfile(name: "Work\u{2800}")
  let nullNoteheadSpoof = makeProfile(name: "Work\u{1D159}")
  let privateUseSpoof = makeProfile(name: "Work\u{E000}")

  #expect(
    AgentProfileSelector.resolve("Work", in: [clean, zeroWidthSpoof])
      == .ambiguous(selector: "Work", candidates: [clean, zeroWidthSpoof])
  )
  #expect(
    AgentProfileSelector.resolve("Work", in: [clean, bidiSpoof])
      == .ambiguous(selector: "Work", candidates: [clean, bidiSpoof])
  )
  #expect(
    AgentProfileSelector.resolve("Work", in: [clean, fullwidthSpoof])
      == .ambiguous(selector: "Work", candidates: [clean, fullwidthSpoof])
  )
  #expect(
    AgentProfileSelector.resolve("Work", in: [clean, brailleSpoof])
      == .ambiguous(selector: "Work", candidates: [clean, brailleSpoof])
  )
  #expect(
    AgentProfileSelector.resolve("Work", in: [clean, nullNoteheadSpoof])
      == .ambiguous(selector: "Work", candidates: [clean, nullNoteheadSpoof])
  )
  #expect(
    AgentProfileSelector.resolve("Work", in: [clean, privateUseSpoof])
      == .ambiguous(selector: "Work", candidates: [clean, privateUseSpoof])
  )
  #expect(
    AgentProfileSelector.resolve("\u{FEFF}Work\u{200B}", in: [clean]) == .resolved(clean)
  )
}

@Test func interleavedZeroWidthBeforeCombiningMarkComposesUnderNFKC() {
  let precomposed = makeProfile(name: "caf\u{00E9}")
  let decomposedWithZWSP = makeProfile(name: "cafe\u{200B}\u{0301}")

  #expect(AgentProfileSelector.normalizedComparableName("cafe\u{200B}\u{0301}") == "caf\u{00E9}")
  #expect(
    AgentProfileSelector.resolve("cafe\u{200B}\u{0301}", in: [precomposed])
      == .resolved(precomposed)
  )
  #expect(
    AgentProfileSelector.resolve("caf\u{00E9}", in: [precomposed, decomposedWithZWSP])
      == .ambiguous(selector: "caf\u{00E9}", candidates: [precomposed, decomposedWithZWSP])
  )
}

@Test func crossScriptHomoglyphsCollideAsAmbiguous() {
  let latinWork = makeProfile(name: "Work")
  let cyrillicWork = makeProfile(name: "W\u{043E}rk")
  let greekWork = makeProfile(name: "W\u{03BF}rk")
  let latinBank = makeProfile(name: "Bank")
  let greekBetaBank = makeProfile(name: "\u{0392}ank")

  #expect(
    AgentProfileSelector.resolve("Work", in: [latinWork, cyrillicWork])
      == .ambiguous(selector: "Work", candidates: [latinWork, cyrillicWork])
  )
  #expect(
    AgentProfileSelector.resolve("WORK", in: [latinWork, cyrillicWork])
      == .ambiguous(selector: "WORK", candidates: [latinWork, cyrillicWork])
  )
  #expect(
    AgentProfileSelector.resolve("Work", in: [latinWork, greekWork])
      == .ambiguous(selector: "Work", candidates: [latinWork, greekWork])
  )
  #expect(
    AgentProfileSelector.resolve("Bank", in: [latinBank, greekBetaBank])
      == .ambiguous(selector: "Bank", candidates: [latinBank, greekBetaBank])
  )
}

@Test func normalizedComparableNameCollapsesInternalWhitespaceAndStripsControls() {
  #expect(
    AgentProfileSelector.normalizedComparableName("  My   Work\t\nProfile\u{200B}\u{202E}  ")
      == "My Work Profile"
  )
  let profile = makeProfile(name: "My   Work\tProfile")
  #expect(AgentProfileSelector.resolve("My Work Profile", in: [profile]) == .resolved(profile))
}

@Test func duplicateProfileNamesReturnAmbiguousWithAllCandidates() {
  let first = makeProfile(name: "Work")
  let second = makeProfile(name: "Work")

  let resolution = AgentProfileSelector.resolve("Work", in: [first, second])
  #expect(resolution == .ambiguous(selector: "Work", candidates: [first, second]))
  if case .ambiguous(_, let candidates) = resolution {
    #expect(candidates.map(\.id) == [first.id, second.id])
  } else {
    Issue.record("Expected .ambiguous resolution for duplicate profile names.")
  }
}

@Test func privateProfileIsRefusedForUUIDProviderEmailEmailAndName() {
  let privateProfile = makeProfile(
    name: "Secret",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "secret@example.com")],
    isPrivate: true
  )
  let regular = makeProfile(name: "Work")
  let profiles = [regular, privateProfile]

  #expect(
    AgentProfileSelector.resolve(privateProfile.id.uuidString, in: profiles)
      == .notFound(selector: privateProfile.id.uuidString)
  )
  #expect(
    AgentProfileSelector.resolve(privateProfile.id.uuidString.lowercased(), in: profiles)
      == .notFound(selector: privateProfile.id.uuidString.lowercased())
  )
  #expect(
    AgentProfileSelector.resolve("google:secret@example.com", in: profiles)
      == .notFound(selector: "google:secret@example.com")
  )
  #expect(
    AgentProfileSelector.resolve("secret@example.com", in: profiles)
      == .notFound(selector: "secret@example.com")
  )
  #expect(
    AgentProfileSelector.resolve("Secret", in: profiles)
      == .notFound(selector: "Secret")
  )
  #expect(
    AgentProfileSelector.resolve("secret", in: profiles)
      == .notFound(selector: "secret")
  )
}

@Test func regularProfileResolvesWhenPrivateProfileSharesNameOrEmail() {
  let regular = makeProfile(
    name: "Work",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "team@example.com")],
    isPrivate: false
  )
  let privateClone = makeProfile(
    name: "Work",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "team@example.com")],
    isPrivate: true
  )
  let profiles = [privateClone, regular]

  #expect(AgentProfileSelector.resolve("Work", in: profiles) == .resolved(regular))
  #expect(AgentProfileSelector.resolve("team@example.com", in: profiles) == .resolved(regular))
  #expect(
    AgentProfileSelector.resolve("google:team@example.com", in: profiles) == .resolved(regular)
  )
  #expect(
    AgentProfileSelector.resolve(privateClone.id.uuidString, in: profiles)
      == .notFound(selector: privateClone.id.uuidString)
  )
}

@Test func crossTierPrivateEmailDoesNotBlockRegularNameMatch() {
  let privateEmailProfile = makeProfile(
    name: "Private Vault",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "shadow@example.com")],
    isPrivate: true
  )
  let regularNamedLikeEmail = makeProfile(name: "shadow@example.com", isPrivate: false)

  #expect(
    AgentProfileSelector.resolve(
      "shadow@example.com",
      in: [privateEmailProfile, regularNamedLikeEmail]
    ) == .resolved(regularNamedLikeEmail)
  )
  #expect(
    AgentProfileSelector.resolve("shadow@example.com", in: [privateEmailProfile])
      == .notFound(selector: "shadow@example.com")
  )
}

@Test func duplicateUUIDExcludesPrivateAndFailsClosedForRegularTwins() {
  let sharedID = UUID()
  let regularTwin = makeProfile(id: sharedID, name: "Regular Twin", isPrivate: false)
  let privateTwin = makeProfile(id: sharedID, name: "Private Twin", isPrivate: true)
  let secondRegularTwin = makeProfile(id: sharedID, name: "Regular Twin 2", isPrivate: false)

  // Private profiles are pre-filtered out, so they never leak existence or collide with regular profiles.
  #expect(
    AgentProfileSelector.resolve(sharedID.uuidString, in: [regularTwin, privateTwin])
      == .resolved(regularTwin)
  )
  #expect(
    AgentProfileSelector.resolve(sharedID.uuidString, in: [privateTwin])
      == .notFound(selector: sharedID.uuidString)
  )
  #expect(
    AgentProfileSelector.resolve(sharedID.uuidString, in: [regularTwin, secondRegularTwin])
      == .ambiguous(selector: sharedID.uuidString, candidates: [regularTwin, secondRegularTwin])
  )
}

@Test func syntacticUUIDAndProviderEmailNeverFallThroughToDecoyNames() {
  let deletedUUID = UUID().uuidString
  let uuidDecoy = makeProfile(name: deletedUUID)
  #expect(
    AgentProfileSelector.resolve(deletedUUID, in: [uuidDecoy])
      == .notFound(selector: deletedUUID)
  )

  let providerDecoy = makeProfile(name: "Google:Alice@example.com")
  #expect(
    AgentProfileSelector.resolve("Google:Alice@example.com", in: [providerDecoy])
      == .notFound(selector: "Google:Alice@example.com")
  )

  // Non-email colon strings still resolve as profile names.
  let projectProfile = makeProfile(name: "Project: Alpha")
  #expect(
    AgentProfileSelector.resolve("Project: Alpha", in: [projectProfile])
      == .resolved(projectProfile)
  )

  // Homoglyph and dotted provider tokens terminate in Step 2 without falling through.
  let homoglyphProviderDecoy = makeProfile(name: "g\u{043E}ogle:alice@example.com")
  #expect(
    AgentProfileSelector.resolve("g\u{043E}ogle:alice@example.com", in: [homoglyphProviderDecoy])
      == .notFound(selector: "g\u{043E}ogle:alice@example.com")
  )
  let dottedProviderDecoy = makeProfile(name: "accounts.google:alice@example.com")
  #expect(
    AgentProfileSelector.resolve("accounts.google:alice@example.com", in: [dottedProviderDecoy])
      == .notFound(selector: "accounts.google:alice@example.com")
  )

  // Missing local or domain part around '@' is not a syntactic email, so names resolve cleanly.
  let atHandleProfile = makeProfile(name: "Team: @work")
  #expect(
    AgentProfileSelector.resolve("Team: @work", in: [atHandleProfile])
      == .resolved(atHandleProfile)
  )
  let trailingAtProfile = makeProfile(name: "Team: alice@")
  #expect(
    AgentProfileSelector.resolve("Team: alice@", in: [trailingAtProfile])
      == .resolved(trailingAtProfile)
  )
}

@Test func emailAndNameConfusableSkeletonCollisionsFailClosed() {
  let latinAccountProfile = makeProfile(
    name: "Engineering",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "alice@example.com")]
  )
  let cyrillicEmailProfile = makeProfile(
    name: "Operations",
    accounts: [
      AgentConnectedAccountCandidate(provider: "google", email: "al\u{0456}ce@example.com")
    ]
  )

  // Step 2 (<provider>:<email>) detects confusable email collision across regular profiles.
  #expect(
    AgentProfileSelector.resolve(
      "google:alice@example.com",
      in: [latinAccountProfile, cyrillicEmailProfile]
    )
      == .ambiguous(
        selector: "google:alice@example.com",
        candidates: [latinAccountProfile, cyrillicEmailProfile]
      )
  )

  // Step 3 (<email>) detects confusable email collision across regular profiles.
  #expect(
    AgentProfileSelector.resolve(
      "alice@example.com",
      in: [latinAccountProfile, cyrillicEmailProfile]
    )
      == .ambiguous(
        selector: "alice@example.com",
        candidates: [latinAccountProfile, cyrillicEmailProfile]
      )
  )

  // Step 4 (name) fails closed if the matched name's skeleton collides with another profile's email.
  let decoyNamedLikeHomoglyphEmail = makeProfile(name: "al\u{0456}ce@example.com")
  #expect(
    AgentProfileSelector.resolve(
      "al\u{0456}ce@example.com",
      in: [decoyNamedLikeHomoglyphEmail, latinAccountProfile]
    )
      == .ambiguous(
        selector: "al\u{0456}ce@example.com",
        candidates: [decoyNamedLikeHomoglyphEmail, latinAccountProfile]
      )
  )
}

@Test func extendedCyrillicAndGreekLookalikesCollideAsAmbiguous() {
  let pairs: [(String, String)] = [
    ("sales", "\u{0455}ales"),
    ("jobs", "\u{0458}obs"),
    ("work", "\u{051D}ork"),
    ("home", "\u{04BB}ome"),
    ("dev", "\u{0501}ev"),
    ("qa", "\u{051B}a"),
    ("lab", "\u{04CF}ab"),
    ("Index", "\u{04C0}ndex"),
    ("core", "\u{03F2}ore"),
    ("jira", "\u{03F3}ira"),
    ("infra", "\u{03B9}nfra"),
    ("kiosk", "\u{03BA}iosk"),
    ("user", "\u{03C5}ser"),
    ("xcode", "\u{03C7}code"),
  ]

  for (latin, spoof) in pairs {
    let first = makeProfile(name: latin)
    let second = makeProfile(name: spoof)
    #expect(
      AgentProfileSelector.resolve(latin, in: [first, second])
        == .ambiguous(selector: latin, candidates: [first, second])
    )
  }
}

@Test func disabledProfileIsPreFilteredAsNotFoundAndNeverCausesTwinAmbiguity() {
  let disabled = makeProfile(
    name: "Locked",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "locked@example.com")],
    isPrivate: false,
    agentEnabled: false
  )

  #expect(
    AgentProfileSelector.resolve(disabled.id.uuidString, in: [disabled])
      == .notFound(selector: disabled.id.uuidString)
  )
  #expect(
    AgentProfileSelector.resolve("google:locked@example.com", in: [disabled])
      == .notFound(selector: "google:locked@example.com")
  )
  #expect(
    AgentProfileSelector.resolve("locked@example.com", in: [disabled])
      == .notFound(selector: "locked@example.com")
  )
  #expect(
    AgentProfileSelector.resolve("Locked", in: [disabled]) == .notFound(selector: "Locked")
  )

  // Disabled twins are pre-filtered so they NEVER leak existence via ambiguity or collisions.
  let enabledTwin = makeProfile(
    name: "Locked",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "enabled@example.com")],
    isPrivate: false,
    agentEnabled: true
  )
  #expect(
    AgentProfileSelector.resolve("Locked", in: [enabledTwin, disabled]) == .resolved(enabledTwin)
  )

  // Interactive email matching works on enabled profiles, while allowEmailMatching: false
  // blocks silent --no-prompt email probing on unapproved profiles.
  #expect(
    AgentProfileSelector.resolve(
      "enabled@example.com", in: [enabledTwin], allowEmailMatching: true
    ) == .resolved(enabledTwin)
  )
  #expect(
    AgentProfileSelector.resolve(
      "enabled@example.com", in: [enabledTwin], allowEmailMatching: false
    ) == .notFound(selector: "enabled@example.com")
  )
  #expect(
    AgentProfileSelector.resolve(
      "google:enabled@example.com", in: [enabledTwin], allowEmailMatching: false
    ) == .notFound(selector: "google:enabled@example.com")
  )
}

@Test func rejectsMaliciousControlsBiDiOversizedAndNFKCBombSelectors() {
  let profiles = [makeProfile(name: "Work")]

  let rejectedInputs = [
    "Work\u{0000}",
    "Work\n",
    "Work\r",
    "Work\t",
    "Work\u{001B}[31m",
    "Work\u{007F}",
    "Work\u{0085}",
    "Work\u{2028}",
    "Work\u{2029}",
    "\u{202E}Work",
    "\u{202A}Work",
    "\u{2066}Work\u{2069}",
    String(repeating: "a", count: AgentProfileSelector.maxSelectorUTF8Bytes + 1),
    String(repeating: "a", count: 100_000),
    String(repeating: "\u{FDFA}", count: 200),
  ]

  for input in rejectedInputs {
    let result = AgentProfileSelector.resolve(input, in: profiles)
    if case .invalidSelector(let reason) = result {
      #expect(!reason.isEmpty)
    } else {
      Issue.record("Expected .invalidSelector for input length \(input.utf8.count), got \(result)")
    }
  }
}

@Test func echoedSelectorIsTruncatedToSafeLength() {
  let longUnknown = String(repeating: "x", count: 300)
  let result = AgentProfileSelector.resolve(longUnknown, in: [makeProfile(name: "Work")])
  if case .notFound(let echoed) = result {
    #expect(echoed.unicodeScalars.count == 128)
  } else {
    Issue.record("Expected .notFound for long unknown selector, got \(result)")
  }
}

@Test func emptyNilWhitespaceAndInvisibleSelectorsReturnEmptySelectorWithoutFallback() {
  let profiles = [makeProfile(name: "Default"), makeProfile(name: "Work")]

  #expect(AgentProfileSelector.resolve(nil, in: profiles) == .emptySelector)
  #expect(AgentProfileSelector.resolve("", in: profiles) == .emptySelector)
  #expect(AgentProfileSelector.resolve("   ", in: profiles) == .emptySelector)
  #expect(AgentProfileSelector.resolve("\u{200B}\u{FEFF}", in: profiles) == .emptySelector)
}

@Test func unknownAndSpaceNameSelectorsReturnNotFoundWithoutFallback() {
  let profiles = [
    makeProfile(name: "Personal"),
    makeProfile(name: "Work"),
  ]

  #expect(
    AgentProfileSelector.resolve("NonExistent", in: profiles) == .notFound(selector: "NonExistent")
  )
  #expect(
    AgentProfileSelector.resolve("Engineering Space", in: profiles)
      == .notFound(selector: "Engineering Space")
  )
  #expect(AgentProfileSelector.resolve("Work", in: []) == .notFound(selector: "Work"))
}

@Test func spacelessProfileResolvesCleanly() {
  let spaceless = makeProfile(name: "Headless Agent", accounts: [], isPrivate: false)

  #expect(AgentProfileSelector.resolve("Headless Agent", in: [spaceless]) == .resolved(spaceless))
  #expect(
    AgentProfileSelector.resolve(spaceless.id.uuidString, in: [spaceless]) == .resolved(spaceless)
  )
}

@Test func precedencePrefersUUIDThenProviderEmailThenEmailThenName() {
  let idA = UUID()
  let idB = UUID()

  let namedLikeEmail = makeProfile(id: idA, name: "alice@example.com")
  let hasConnectedEmail = makeProfile(
    id: idB,
    name: "Engineering",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "alice@example.com")]
  )

  // Email beats profile name.
  #expect(
    AgentProfileSelector.resolve("alice@example.com", in: [namedLikeEmail, hasConnectedEmail])
      == .resolved(hasConnectedEmail)
  )

  // UUID beats name even if another profile is named after the UUID string.
  let namedLikeUUID = makeProfile(name: idB.uuidString)
  #expect(
    AgentProfileSelector.resolve(idB.uuidString, in: [namedLikeUUID, hasConnectedEmail])
      == .resolved(hasConnectedEmail)
  )
}

@Test func candidateModelsRoundTripCodable() throws {
  let candidate = makeProfile(
    name: "Work",
    accounts: [
      AgentConnectedAccountCandidate(
        provider: "google",
        email: "alice@example.com",
        displayName: "Alice"
      )
    ],
    isPrivate: false,
    agentEnabled: false
  )

  let encoded = try JSONEncoder().encode(candidate)
  let decoded = try JSONDecoder().decode(AgentProfileCandidate.self, from: encoded)
  #expect(decoded == candidate)
}

@Test func disabledAndUnknownProfilesProduceIdenticalAntiEnumerationWireError() throws {
  let disabled = makeProfile(
    name: "PrivateWork",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "hidden@example.com")],
    isPrivate: false,
    agentEnabled: false
  )

  let disabledResolution = AgentProfileSelector.resolve("hidden@example.com", in: [disabled])
  let missingResolution = AgentProfileSelector.resolve("doesnotexist@example.com", in: [disabled])

  let disabledWire = try #require(disabledResolution.wireError)
  let missingWire = try #require(missingResolution.wireError)

  #expect(disabledWire == missingWire)
  #expect(disabledWire == AgentProfileSelectionError.profileUnavailableWireError)
  #expect(disabledWire.code == .profileNotFound)
  #expect(disabledWire.message == "Profile not found or AI agent control is not enabled for it.")
  #expect(disabledWire.code.exitCode == .notFound)
  #expect(disabledWire.hint == missingWire.hint)
  #expect(disabledWire.retryable == false)
  // Wire errors must never echo raw guessed email/selector strings.
  #expect(!disabledWire.message.contains("hidden@example.com"))
  #expect(!(disabledWire.hint ?? "").contains("hidden@example.com"))

  // [F5a] allowEmailMatching: false must not probe other profiles' accounts for name collisions.
  let namedLikeEmail = makeProfile(name: "probe@example.com", agentEnabled: true)
  let otherWithAccount = makeProfile(
    name: "Other",
    accounts: [AgentConnectedAccountCandidate(provider: "google", email: "probe@example.com")],
    agentEnabled: true
  )
  #expect(
    AgentProfileSelector.resolve(
      "probe@example.com",
      in: [namedLikeEmail, otherWithAccount],
      allowEmailMatching: false
    ) == .resolved(namedLikeEmail)
  )
}

@Test func uppercaseCyrillicConfusablesAreDetectedAsAmbiguous() {
  let pairs: [(String, String)] = [
    ("Pay", "Pa\u{0423}"),  // Cyrillic Capital U (U+0423)
    ("Home", "\u{04BA}ome"),  // Cyrillic Capital Shha (U+04BA)
    ("Dev", "\u{0500}ev"),  // Cyrillic Capital Komi De (U+0500)
  ]

  for (latin, spoofed) in pairs {
    let realProfile = makeProfile(name: latin)
    let decoyProfile = makeProfile(name: spoofed)
    let resolution = AgentProfileSelector.resolve(latin, in: [realProfile, decoyProfile])
    if case .ambiguous(_, let candidates) = resolution {
      #expect(candidates.count == 2)
    } else {
      Issue.record(
        "Expected ambiguous collision between '\(latin)' and '\(spoofed)', got \(resolution)")
    }
  }
}

@Test func expandedConfusablesAndNonspacingMarksCollideAsAmbiguous() {
  let pairs: [(String, String)] = [
    ("Work", "Wor\u{043A}"),  // Cyrillic small ka (U+043A)
    ("Pay", "Pa\u{04AF}"),  // Cyrillic small straight u (U+04AF)
    ("Pay", "Pa\u{04AE}"),  // Cyrillic capital straight u (U+04AE)
    ("Inbox", "\u{0131}nbox"),  // Latin small dotless i (U+0131)
    ("Inbox", "\u{0130}nbox"),  // Latin capital I with dot above (U+0130)
    ("Alpha", "\u{0251}lpha"),  // IPA script alpha (U+0251)
    ("Google", "\u{0261}oogle"),  // IPA script g (U+0261)
    ("Work", "W\u{0585}rk"),  // Armenian small oh (U+0585)
    ("User", "\u{057D}ser"),  // Armenian small seh (U+057D)
    ("Work", "W\u{0307}ork"),  // Combining dot above (nonspacingMark)
    ("Finance", "Fi\u{0301}nance"),  // Combining acute accent (nonspacingMark)
  ]

  for (latin, spoofed) in pairs {
    let realProfile = makeProfile(name: latin)
    let decoyProfile = makeProfile(name: spoofed)
    let resolution = AgentProfileSelector.resolve(latin, in: [realProfile, decoyProfile])
    if case .ambiguous(_, let candidates) = resolution {
      #expect(candidates.count == 2)
    } else {
      Issue.record(
        "Expected ambiguous collision between '\(latin)' and '\(spoofed)', got \(resolution)")
    }
  }
}
