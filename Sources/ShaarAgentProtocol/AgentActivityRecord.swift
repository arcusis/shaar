// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation

/// Outcome recorded for an agent control action in the local activity log.
public enum AgentActivityOutcome: String, Codable, CaseIterable, Equatable, Sendable {
  case allowed
  case denied
  case blocked
  case error
  case stopped
  case paused
  case revoked
}

/// Structured audit entry for an AI agent action.
///
/// Privacy invariants:
/// - Entries store only origin host (never paths, queries, fragments, or URL credentials) so
///   sensitive tokens and private URLs never enter the activity log.
/// - Failed profile resolution for disabled or private profiles must record `profileID = nil` and
///   `errorCode = .profileNotFound` (never the disabled/private profile UUID or `.profileDisabled`).
public struct AgentActivityRecord: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public let timestamp: Date
  public let agentID: String
  public let agentDisplayName: String
  /// What was proven about the program when it acted. It says nothing about the program today.
  public let trustTier: AgentTrustTier
  public let profileID: UUID?
  public let action: String
  public let originHost: String?
  public let outcome: AgentActivityOutcome
  public let errorCode: AgentErrorCode?
  public let durationMs: Int?

  public init(
    id: UUID = UUID(),
    timestamp: Date = Date(),
    agentID: String,
    agentDisplayName: String,
    trustTier: AgentTrustTier,
    profileID: UUID? = nil,
    action: String,
    originHost: String? = nil,
    outcome: AgentActivityOutcome,
    errorCode: AgentErrorCode? = nil,
    durationMs: Int? = nil
  ) {
    self.id = id
    self.timestamp = timestamp
    self.agentID = agentID
    self.agentDisplayName = agentDisplayName
    self.trustTier = trustTier
    self.profileID = profileID
    self.action = action
    self.originHost = originHost
    self.outcome = outcome
    self.errorCode = errorCode
    self.durationMs = durationMs
  }

  /// An entry without a trust, or with one that this version does not know, counts as unverified.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(UUID.self, forKey: .id)
    timestamp = try values.decode(Date.self, forKey: .timestamp)
    agentID = try values.decode(String.self, forKey: .agentID)
    agentDisplayName = try values.decode(String.self, forKey: .agentDisplayName)
    trustTier =
      (try? values.decode(AgentTrustTier.self, forKey: .trustTier)) ?? .adHocOrUnsigned
    profileID = try values.decodeIfPresent(UUID.self, forKey: .profileID)
    action = try values.decode(String.self, forKey: .action)
    originHost = try values.decodeIfPresent(String.self, forKey: .originHost)
    outcome = try values.decode(AgentActivityOutcome.self, forKey: .outcome)
    errorCode = try values.decodeIfPresent(AgentErrorCode.self, forKey: .errorCode)
    durationMs = try values.decodeIfPresent(Int.self, forKey: .durationMs)
  }

  /// Extracts ONLY `host[:port]` from an `http` or `https` URL string using a strict host
  /// allowlist, stripping scheme, credentials, path, query, and fragment. Returns `nil` for
  /// non-http(s), percent-encoded, IPv6 zone-ID, or malformed hosts.
  public static func sanitizedOriginHost(from urlString: String?) -> String? {
    guard let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    guard let components = URLComponents(string: raw),
      let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let encodedHost = components.percentEncodedHost,
      !encodedHost.isEmpty,
      !encodedHost.contains("%"),
      let rawHost = components.host,
      !rawHost.isEmpty,
      !rawHost.contains("%")
    else {
      return nil
    }

    let formattedHost: String
    if rawHost.contains(":") {
      let candidateIPv6: String
      if rawHost.hasPrefix("[") && rawHost.hasSuffix("]") {
        candidateIPv6 = String(rawHost.dropFirst().dropLast())
      } else {
        candidateIPv6 = rawHost
      }
      var address = in6_addr()
      guard !candidateIPv6.isEmpty,
        !candidateIPv6.contains("%"),
        inet_pton(AF_INET6, candidateIPv6, &address) == 1
      else {
        return nil
      }
      formattedHost = "[\(candidateIPv6.lowercased())]"
    } else {
      let lowercased = rawHost.lowercased()
      guard isValidDNSOrIPv4Host(lowercased) else {
        return nil
      }
      formattedHost = lowercased
    }

    if let port = components.port {
      guard (1...65535).contains(port) else { return nil }
      return "\(formattedHost):\(port)"
    }
    return formattedHost
  }

  private static func isValidDNSOrIPv4Host(_ host: String) -> Bool {
    guard !host.isEmpty, host.utf8.count <= 253 else {
      return false
    }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard !labels.isEmpty else { return false }
    for label in labels {
      let bytes = Array(label.utf8)
      guard !bytes.isEmpty, bytes.count <= 63 else { return false }
      guard isASCIIAlphaNumeric(bytes.first!), isASCIIAlphaNumeric(bytes.last!) else {
        return false
      }
      for byte in bytes where !isASCIIAlphaNumeric(byte) && byte != 0x2D {  // '-'
        return false
      }
    }
    return true
  }

  private static func isASCIIAlphaNumeric(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte) || (0x61...0x7A).contains(byte)
  }
}
