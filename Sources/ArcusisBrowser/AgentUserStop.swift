// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import CryptoKit
  import Foundation
  import ShaarAgentProtocol

  /// An agent the user stopped in one profile. Only the user lets it in again, in Settings.
  struct AgentUserStop: Codable, Equatable, Sendable {
    static let maxDigests = 100

    let peerKey: AgentPeerKey
    let profileID: UUID
    let displayName: String
    /// What was proven about the program when the user answered. Only for showing it in Settings:
    /// what a program may do depends on the check of its present connection.
    let trustTier: AgentTrustTier
    /// Recognizes a program that gets a new `peerKey` with every connection. Empty for our tool.
    let programDigests: [String]
    let stoppedAt: Date

    init(
      peerKey: AgentPeerKey, profileID: UUID, displayName: String, trustTier: AgentTrustTier,
      programDigests: [String] = [], stoppedAt: Date = Date()
    ) {
      self.peerKey = peerKey
      self.profileID = profileID
      self.displayName = displayName
      self.trustTier = trustTier
      self.programDigests = programDigests
      self.stoppedAt = stoppedAt
    }

    func covers(peerKey: AgentPeerKey, programDigests: [String], profileID: UUID) -> Bool {
      profileID == self.profileID
        && (peerKey == self.peerKey
          || !Set(programDigests).isDisjoint(with: self.programDigests))
    }

    func covers(_ other: AgentUserStop) -> Bool {
      covers(
        peerKey: other.peerKey, programDigests: other.programDigests, profileID: other.profileID)
    }

    func covers(_ approval: AgentApproval) -> Bool {
      covers(
        peerKey: approval.peerKey, programDigests: approval.programDigests,
        profileID: approval.profileID)
    }

    func covers(_ peer: VerifiedAgentPeer, profileID: UUID) -> Bool {
      covers(peerKey: peer.peerKey, programDigests: peer.programDigests, profileID: profileID)
    }

    /// The marks seen last are kept, because they say what the program is now.
    func recognizing(earlier: [String] = [], now: [String] = []) -> AgentUserStop {
      let marks = (earlier + programDigests + now).reversed().reduce(into: [String]()) {
        if !$0.contains($1) { $0.append($1) }
      }
      return AgentUserStop(
        peerKey: peerKey, profileID: profileID, displayName: displayName, trustTier: trustTier,
        programDigests: marks.prefix(Self.maxDigests).reversed(), stoppedAt: stoppedAt)
    }
  }

  extension VerifiedAgentPeer {
    /// Marks of a program that stay the same over its connections: where it is and what code it
    /// runs. A copy in another folder still matches by code, and a changed file still matches by
    /// place. An app with a proven name matches by this name too.
    var programDigests: [String] {
      guard !isEligibleForAlwaysApproval else { return [] }
      let marks = [
        executablePath.map { "path:\($0)" }, cdHashHex.map { "code:\($0.lowercased())" },
        provenName,
      ].compactMap { $0 }
      return (marks.isEmpty ? ["unidentified"] : marks).map { mark in
        SHA256.hash(data: Data(mark.utf8)).map { String(format: "%02x", $0) }.joined()
      }
    }

    private var provenName: String? {
      guard case .provenApp(let teamID, let signingID) = rateLimitBucket else { return nil }
      return "app:\(teamID):\(signingID)"
    }
  }
#endif
