// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Wire-level protocol limits and version constants shared by the browser host and CLI clients.
public enum AgentProtocolConstants {
  public static let schemaVersion: Int = 1
  public static let protocolVersion: Int = 1
  public static let maxPreAuthFrameBytes: Int = 16_384
  public static let maxFrameBytes: Int = 8 * 1024 * 1024
  public static let maxOutboundQueueBytes: Int = 16 * 1024 * 1024
  public static let maxNestingDepth: Int = 32
  public static let maxJSONStructuralNodes: Int = 262_144
  public static let maxConcurrentConnections: Int = 32
  public static let maxUnauthenticatedConnections: Int = 4
  public static let maxSunPathLength: Int = 103
  public static let handshakeTimeoutSeconds: Double = 3
  public static let frameTimeoutSeconds: Double = 5
  public static let writeTimeoutSeconds: Double = 5
  public static let confirmationTTLSeconds: Double = 120
  public static let approvalArmingDelaySeconds: Double = 0.6
}

/// Shared Shaar engine ABI gate for browser automation capabilities.
public enum AgentEngineAutomationABI: Sendable {
  public static let minimumABIMinor: UInt32 = 28
  public static let capabilityAutomation: UInt = 4

  /// Returns `true` when the engine reports at least `minimumABIMinor` and advertises
  /// `capabilityAutomation` in its capability bitmask.
  public static func isSupported(abiMinor: UInt32, capabilities: UInt) -> Bool {
    abiMinor >= minimumABIMinor && (capabilities & capabilityAutomation) == capabilityAutomation
  }
}

/// Permission tier granted to an AI agent for browser control actions.
public enum AgentPermissionLevel: String, Codable, CaseIterable, Equatable, Sendable {
  case read
  case ask
  case full

  /// Default permission assigned to newly registered agents.
  public static let defaultForNewAgent: AgentPermissionLevel = .ask

  private var rank: Int {
    switch self {
    case .read: return 0
    case .ask: return 1
    case .full: return 2
    }
  }

  /// Returns whether this permission level is at least as permissive as `required`.
  public func satisfies(_ required: AgentPermissionLevel) -> Bool {
    rank >= required.rank
  }
}

/// Lifetime of an AI agent's approval grant for a profile.
public enum AgentApprovalLifetime: String, Codable, CaseIterable, Equatable, Sendable {
  /// Valid only until Shaar quits; never persisted across launches.
  case untilQuit
  /// Persisted across launches for verified code-signed agents.
  case always
}

/// Closed set of RPC methods exposed over the local agent control socket.
///
/// Privacy invariant: `status` must never expose total profile counts, profile names, or connected
/// accounts; it reports only host availability and protocol metadata.
public enum AgentMethod: String, Codable, CaseIterable, Equatable, Sendable {
  case status
  case profiles
  case tabs
  case windowsList
  case windowsCreate
  case windowsFocus
  case windowsClose
  case open
  case snapshot
  case click
  case fill
  case press
  case scroll
  case wait
  case upload
  case screenshot
  case downloadsList
  case downloadGet
  case downloadWait
  case closeTab

  /// Minimum permission level required to invoke this method, or `nil` for discovery methods.
  public var minimumLevel: AgentPermissionLevel? {
    switch self {
    case .status, .profiles:
      return nil
    case .tabs, .windowsList, .snapshot, .wait, .screenshot, .downloadsList, .downloadGet:
      return .read
    case .windowsCreate, .windowsFocus, .windowsClose, .open, .click, .fill, .press, .scroll,
      .upload, .downloadWait, .closeTab:
      return .ask
    }
  }

  /// Whether this method operates on a specific browser profile and requires profile selection.
  public var requiresProfile: Bool {
    switch self {
    case .status, .profiles:
      return false
    case .tabs, .windowsList, .windowsCreate, .windowsFocus, .windowsClose, .open, .snapshot,
      .click, .fill, .press, .scroll, .wait, .upload, .screenshot, .downloadsList, .downloadGet,
      .downloadWait, .closeTab:
      return true
    }
  }

  /// Whether this method mutates browser or page state.
  public var isMutating: Bool {
    minimumLevel == .ask
  }
}

/// Process exit codes returned by the CLI corresponding to structured RPC error categories.
public enum AgentExitCode: Int32, Codable, CaseIterable, Equatable, Sendable {
  case ok = 0
  case internalError = 1
  case usageError = 2
  case permissionDenied = 3
  case notFound = 4
  case timeout = 5
  case policyRefused = 6
  case unavailable = 7
}

/// Structured machine-readable error codes returned over the agent RPC wire protocol.
public enum AgentErrorCode: String, Codable, CaseIterable, Equatable, Sendable {
  case internalError
  case engineError
  case invalidRequest
  case invalidArgument
  case profileAmbiguous
  case profileRequired
  case permissionDenied
  case profileDisabled
  case agentRevoked
  case agentPaused
  case confirmationRequired
  case confirmationDenied
  case confirmationExpired
  case consentSheetActive
  case rateLimited
  case busy
  case profileNotFound
  case tabNotFound
  case windowNotFound
  case staleRef
  case targetOccluded
  case targetMutated
  case timeout
  case privateWindowRefused
  case restrictedURLRefused
  case sensitiveFieldRefused
  case dangerousDownloadRefused
  case fileAccessRefused
  case extensionSurfaceRefused
  case unsupportedEngineCapability
  case appNotRunning
  case socketUnavailable
  case protocolMismatch
  case peerVerificationFailed
  case frameTooLarge
  case nestingTooDeep
  case wrongProfile
  case storeIntegrityFailed
  case serverVerificationFailed
  case paymentRequestRefused
  case webstoreRefused
  case approvalCooldown
  case approvalQueueFull
  case downloadNotFound

  /// CLI exit code associated with this error.
  public var exitCode: AgentExitCode {
    switch self {
    case .internalError, .engineError, .unsupportedEngineCapability, .storeIntegrityFailed:
      return .internalError
    case .invalidRequest, .invalidArgument, .profileAmbiguous, .profileRequired, .frameTooLarge,
      .nestingTooDeep:
      return .usageError
    case .permissionDenied, .agentRevoked, .agentPaused, .confirmationRequired,
      .confirmationDenied, .rateLimited, .wrongProfile, .approvalCooldown, .approvalQueueFull:
      return .permissionDenied
    case .profileNotFound, .profileDisabled, .tabNotFound, .windowNotFound, .staleRef,
      .targetOccluded, .targetMutated, .downloadNotFound:
      return .notFound
    case .timeout, .confirmationExpired:
      return .timeout
    case .privateWindowRefused, .restrictedURLRefused, .sensitiveFieldRefused,
      .dangerousDownloadRefused, .fileAccessRefused, .extensionSurfaceRefused,
      .paymentRequestRefused, .webstoreRefused:
      return .policyRefused
    case .appNotRunning, .socketUnavailable, .protocolMismatch, .peerVerificationFailed,
      .serverVerificationFailed, .consentSheetActive, .busy:
      return .unavailable
    }
  }

  /// Whether retrying the request (possibly after backoff or a fresh snapshot) may succeed.
  public var retryable: Bool {
    switch self {
    case .engineError, .agentPaused, .confirmationRequired, .confirmationExpired,
      .consentSheetActive, .rateLimited, .busy, .staleRef, .targetOccluded, .targetMutated,
      .timeout, .appNotRunning, .socketUnavailable, .approvalCooldown, .approvalQueueFull:
      return true
    case .internalError, .invalidRequest, .invalidArgument, .profileAmbiguous, .profileRequired,
      .permissionDenied, .profileDisabled, .agentRevoked, .confirmationDenied, .profileNotFound,
      .tabNotFound, .windowNotFound, .downloadNotFound, .privateWindowRefused,
      .restrictedURLRefused, .sensitiveFieldRefused, .dangerousDownloadRefused,
      .fileAccessRefused, .extensionSurfaceRefused, .paymentRequestRefused, .webstoreRefused,
      .unsupportedEngineCapability, .protocolMismatch, .peerVerificationFailed,
      .serverVerificationFailed, .wrongProfile, .storeIntegrityFailed, .frameTooLarge,
      .nestingTooDeep:
      return false
    }
  }
}

/// Wire request envelope sent from a client to the browser host.
public struct AgentRPCRequest: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let id: JSONRPCID
  public let method: AgentMethod
  public let profileSelector: String?
  public let params: [String: JSONValue]
  public let clientHint: String?

  public init(
    schemaVersion: Int = AgentProtocolConstants.schemaVersion,
    id: JSONRPCID,
    method: AgentMethod,
    profileSelector: String? = nil,
    params: [String: JSONValue] = [:],
    clientHint: String? = nil
  ) {
    self.schemaVersion = schemaVersion
    self.id = id
    self.method = method
    self.profileSelector = profileSelector
    self.params = params
    self.clientHint = clientHint
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion
    case id
    case method
    case profileSelector
    case params
    case clientHint
  }

  private struct UnknownKeyProbe: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init?(stringValue: String) {
      self.stringValue = stringValue
    }

    init?(intValue: Int) {
      return nil
    }
  }

  public init(from decoder: Decoder) throws {
    let rawContainer = try decoder.container(keyedBy: UnknownKeyProbe.self)
    for key in rawContainer.allKeys where CodingKeys(rawValue: key.stringValue) == nil {
      throw DecodingError.dataCorrupted(
        DecodingError.Context(
          codingPath: decoder.codingPath + [key],
          debugDescription: "Unknown top-level AgentRPCRequest key '\(key.stringValue)'."))
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
    id = try container.decode(JSONRPCID.self, forKey: .id)
    method = try container.decode(AgentMethod.self, forKey: .method)
    profileSelector = try container.decodeIfPresent(String.self, forKey: .profileSelector)
    params = try container.decodeIfPresent([String: JSONValue].self, forKey: .params) ?? [:]
    clientHint = try container.decodeIfPresent(String.self, forKey: .clientHint)
  }
}

/// Structured error payload inside an `AgentRPCResponse`.
public struct AgentRPCError: Codable, Equatable, Sendable {
  public let code: AgentErrorCode
  public let message: String
  public let retryable: Bool
  public let hint: String?
  public let details: [String: JSONValue]?

  public init(
    code: AgentErrorCode,
    message: String,
    retryable: Bool? = nil,
    hint: String? = nil,
    details: [String: JSONValue]? = nil
  ) {
    self.code = code
    self.message = message
    self.retryable = retryable ?? code.retryable
    self.hint = hint
    self.details = details
  }
}

/// Wire response envelope returned from the browser host to a client.
///
/// Trusted host metadata is placed in `data`, while untrusted web page content (DOM text,
/// titles, aria labels, snapshots) is segregated under `untrusted`.
public struct AgentRPCResponse: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let id: JSONRPCID
  public let ok: Bool
  public let data: JSONValue?
  public let untrusted: JSONValue?
  public let error: AgentRPCError?

  public init(
    schemaVersion: Int = AgentProtocolConstants.schemaVersion,
    id: JSONRPCID,
    ok: Bool,
    data: JSONValue? = nil,
    untrusted: JSONValue? = nil,
    error: AgentRPCError? = nil
  ) {
    self.schemaVersion = schemaVersion
    self.id = id
    self.ok = ok
    self.data = data
    self.untrusted = untrusted
    self.error = error
  }

  public static func success(
    id: JSONRPCID,
    data: JSONValue? = nil,
    untrusted: JSONValue? = nil
  ) -> AgentRPCResponse {
    AgentRPCResponse(
      schemaVersion: AgentProtocolConstants.schemaVersion,
      id: id,
      ok: true,
      data: data,
      untrusted: untrusted,
      error: nil)
  }

  public static func failure(
    id: JSONRPCID,
    code: AgentErrorCode,
    message: String,
    hint: String? = nil,
    details: [String: JSONValue]? = nil
  ) -> AgentRPCResponse {
    AgentRPCResponse(
      schemaVersion: AgentProtocolConstants.schemaVersion,
      id: id,
      ok: false,
      data: nil,
      untrusted: nil,
      error: AgentRPCError(
        code: code,
        message: message,
        retryable: code.retryable,
        hint: hint,
        details: details))
  }
}

/// Non-sensitive summary of a signed-in account associated with a browser profile.
public struct AgentConnectedAccountSummary: Codable, Equatable, Sendable {
  public let service: String
  public let label: String

  public init(service: String, label: String) {
    self.service = service
    self.label = label
  }
}

/// Summary of a workspace / space inside a browser profile.
public struct AgentSpaceSummary: Codable, Equatable, Sendable {
  public let id: UUID
  public let name: String
  public let tabCount: Int
  public let isActive: Bool

  public init(id: UUID, name: String, tabCount: Int, isActive: Bool = false) {
    self.id = id
    self.name = name
    self.tabCount = tabCount
    self.isActive = isActive
  }
}

/// Discovery summary of an enabled browser profile returned by the `profiles` RPC method.
///
/// Privacy invariants:
/// - Only profiles with AI Agent Control enabled are ever returned (so no `agentControlEnabled`
///   boolean is exposed and disabled/private profiles are completely omitted).
/// - `connectedAccounts`, `spaces`, `openTabCount`, `isActive`, and `isDefault` are optional and
///   must be omitted (`nil`) for callers not yet approved for the profile so email addresses,
///   workspace names, and live browsing activity are never leaked to unapproved local processes.
public struct AgentProfileSummary: Codable, Equatable, Sendable {
  public let id: UUID
  public let name: String
  public let slug: String
  public let isDefault: Bool?
  public let isActive: Bool?
  public let openTabCount: Int?
  public let spaces: [AgentSpaceSummary]?
  public let connectedAccounts: [AgentConnectedAccountSummary]?
  public let permissionLevel: AgentPermissionLevel?
  public let approvalLifetime: AgentApprovalLifetime?

  public init(
    id: UUID,
    name: String,
    slug: String,
    isDefault: Bool? = nil,
    isActive: Bool? = nil,
    openTabCount: Int? = nil,
    spaces: [AgentSpaceSummary]? = nil,
    connectedAccounts: [AgentConnectedAccountSummary]? = nil,
    permissionLevel: AgentPermissionLevel? = nil,
    approvalLifetime: AgentApprovalLifetime? = nil
  ) {
    self.id = id
    self.name = name
    self.slug = slug
    self.isDefault = isDefault
    self.isActive = isActive
    self.openTabCount = openTabCount
    self.spaces = spaces
    self.connectedAccounts = connectedAccounts
    self.permissionLevel = permissionLevel
    self.approvalLifetime = approvalLifetime
  }

  /// Returns a minimal discovery summary omitting accounts, spaces, tab counts, grant metadata,
  /// and active state for callers that are not yet approved for this profile.
  public func redactingUnapprovedAccounts() -> AgentProfileSummary {
    AgentProfileSummary(
      id: id,
      name: name,
      slug: slug,
      isDefault: nil,
      isActive: nil,
      openTabCount: nil,
      spaces: nil,
      connectedAccounts: nil,
      permissionLevel: nil,
      approvalLifetime: nil
    )
  }
}
