// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

@Suite("AgentProtocolTypes")
struct AgentProtocolTypesTests {
  @Test func constantsMatchProtocolSpecification() {
    #expect(AgentProtocolConstants.schemaVersion == 1)
    #expect(AgentProtocolConstants.protocolVersion == 1)
    #expect(AgentProtocolConstants.maxFrameBytes == 8 * 1024 * 1024)
    #expect(AgentProtocolConstants.maxOutboundQueueBytes == 16 * 1024 * 1024)
    #expect(AgentProtocolConstants.maxNestingDepth == 32)
    #expect(AgentProtocolConstants.maxJSONStructuralNodes == 262_144)
    #expect(AgentProtocolConstants.maxConcurrentConnections == 32)
    #expect(AgentProtocolConstants.maxUnauthenticatedConnections == 4)
    #expect(AgentProtocolConstants.maxSunPathLength == 103)
    #expect(AgentProtocolConstants.handshakeTimeoutSeconds == 3)
    #expect(AgentProtocolConstants.frameTimeoutSeconds == 5)
    #expect(AgentProtocolConstants.writeTimeoutSeconds == 5)
    #expect(AgentProtocolConstants.confirmationTTLSeconds == 120)
    #expect(AgentProtocolConstants.approvalArmingDelaySeconds == 0.6)
  }

  @Test func automationNeedsEngineABIMinor28() {
    #expect(AgentEngineAutomationABI.minimumABIMinor == 28)
  }

  @Test func permissionLevelDefaultsAndOrdering() {
    #expect(AgentPermissionLevel.defaultForNewAgent == .ask)
    #expect(AgentPermissionLevel.read.satisfies(.read))
    #expect(!AgentPermissionLevel.read.satisfies(.ask))
    #expect(!AgentPermissionLevel.read.satisfies(.full))
    #expect(AgentPermissionLevel.ask.satisfies(.read))
    #expect(AgentPermissionLevel.ask.satisfies(.ask))
    #expect(!AgentPermissionLevel.ask.satisfies(.full))
    #expect(AgentPermissionLevel.full.satisfies(.read))
    #expect(AgentPermissionLevel.full.satisfies(.ask))
    #expect(AgentPermissionLevel.full.satisfies(.full))
  }

  @Test func anOptionShaarDoesNotReadIsNamed() {
    func unknown(_ method: AgentMethod, _ names: [String]) -> String? {
      let params = Dictionary(uniqueKeysWithValues: names.map { ($0, JSONValue.bool(true)) })
      return AgentRPCRequest(id: .int(1), method: method, params: params).unknownOption
    }
    for method in AgentMethod.allCases {
      #expect(unknown(method, method.options + ["noPrompt"]) == nil)
      #expect(unknown(method, method.options + ["newWindow"]) == "newWindow")
    }
    #expect(unknown(.click, ["tabId", "modifiers", "button"]) == "button")
  }

  @Test func methodPermissionsAndProfileRequirementsAreComplete() throws {
    let discoveryMethods: Set<AgentMethod> = [.status, .profiles]
    let readMethods: Set<AgentMethod> = [
      .tabs, .windowsList, .snapshot, .wait, .screenshot, .downloadsList, .downloadGet,
    ]
    let mutatingMethods: Set<AgentMethod> = [
      .windowsCreate, .windowsFocus, .windowsClose, .open, .click, .fill, .press, .scroll,
      .upload, .downloadWait, .closeTab,
    ]

    #expect(
      discoveryMethods.union(readMethods).union(mutatingMethods) == Set(AgentMethod.allCases))
    #expect(AgentMethod.allCases.count == 20)

    for method in AgentMethod.allCases {
      let encoded = try JSONEncoder().encode(method)
      let decoded = try JSONDecoder().decode(AgentMethod.self, from: encoded)
      #expect(decoded == method)

      if discoveryMethods.contains(method) {
        #expect(method.minimumLevel == nil)
        #expect(!method.requiresProfile)
      } else if readMethods.contains(method) {
        #expect(method.minimumLevel == .read)
        #expect(method.requiresProfile)
      } else {
        #expect(method.minimumLevel == .ask)
        #expect(method.requiresProfile)
      }
    }
  }

  @Test func allErrorCodesMapToNonOkExitCodes() throws {
    #expect(AgentErrorCode.allCases.count == 45)

    let expectedExitCodes: [AgentErrorCode: AgentExitCode] = [
      .internalError: .internalError,
      .engineError: .internalError,
      .unsupportedEngineCapability: .internalError,
      .storeIntegrityFailed: .internalError,
      .invalidRequest: .usageError,
      .invalidArgument: .usageError,
      .profileAmbiguous: .usageError,
      .profileRequired: .usageError,
      .frameTooLarge: .usageError,
      .nestingTooDeep: .usageError,
      .permissionDenied: .permissionDenied,
      .profileDisabled: .notFound,
      .agentRevoked: .permissionDenied,
      .agentPaused: .permissionDenied,
      .agentStoppedByUser: .permissionDenied,
      .confirmationRequired: .permissionDenied,
      .confirmationDenied: .permissionDenied,
      .rateLimited: .permissionDenied,
      .wrongProfile: .permissionDenied,
      .approvalCooldown: .permissionDenied,
      .approvalQueueFull: .permissionDenied,
      .profileNotFound: .notFound,
      .tabNotFound: .notFound,
      .windowNotFound: .notFound,
      .staleRef: .notFound,
      .targetOccluded: .notFound,
      .targetMutated: .notFound,
      .downloadNotFound: .notFound,
      .timeout: .timeout,
      .confirmationExpired: .timeout,
      .privateWindowRefused: .policyRefused,
      .restrictedURLRefused: .policyRefused,
      .sensitiveFieldRefused: .policyRefused,
      .dangerousDownloadRefused: .policyRefused,
      .fileAccessRefused: .policyRefused,
      .extensionSurfaceRefused: .policyRefused,
      .paymentRequestRefused: .policyRefused,
      .webstoreRefused: .policyRefused,
      .appNotRunning: .unavailable,
      .socketUnavailable: .unavailable,
      .protocolMismatch: .unavailable,
      .peerVerificationFailed: .unavailable,
      .serverVerificationFailed: .unavailable,
      .consentSheetActive: .unavailable,
      .busy: .unavailable,
    ]

    #expect(Set(expectedExitCodes.keys) == Set(AgentErrorCode.allCases))

    var seenExitCodes: Set<AgentExitCode> = []
    for code in AgentErrorCode.allCases {
      #expect(code.exitCode == expectedExitCodes[code])
      #expect(code.exitCode != .ok)
      seenExitCodes.insert(code.exitCode)

      let encoded = try JSONEncoder().encode(code)
      let decoded = try JSONDecoder().decode(AgentErrorCode.self, from: encoded)
      #expect(decoded == code)
    }

    let expectedNonOkExits = Set(AgentExitCode.allCases).subtracting([.ok])
    #expect(seenExitCodes == expectedNonOkExits)

    #expect(AgentErrorCode.staleRef.retryable)
    #expect(AgentErrorCode.timeout.retryable)
    #expect(AgentErrorCode.rateLimited.retryable)
    #expect(!AgentErrorCode.agentRevoked.retryable)
    #expect(!AgentErrorCode.agentStoppedByUser.retryable)
    #expect(!AgentErrorCode.privateWindowRefused.retryable)
    #expect(!AgentErrorCode.peerVerificationFailed.retryable)
  }

  @Test func rpcRequestAndResponseRoundTrip() throws {
    let request = AgentRPCRequest(
      id: .string("req-42"),
      method: .click,
      profileSelector: "work",
      params: ["ref": .string("e12"), "tabId": .int(7)],
      clientHint: "cli-test")

    let requestData = try JSONEncoder().encode(request)
    let decodedRequest = try JSONDecoder().decode(AgentRPCRequest.self, from: requestData)
    #expect(decodedRequest == request)

    // Minimal wire request without optional params defaults to empty dictionary.
    let minimalJSON = #"{"schemaVersion":1,"id":9,"method":"status"}"#
    let decodedMinimal = try JSONDecoder().decode(
      AgentRPCRequest.self, from: Data(minimalJSON.utf8))
    #expect(decodedMinimal.id == .int(9))
    #expect(decodedMinimal.method == .status)
    #expect(decodedMinimal.params.isEmpty)
    #expect(decodedMinimal.profileSelector == nil)

    // Unknown top-level keys MUST be rejected strictly.
    let unknownKeyJSON = #"{"schemaVersion":1,"id":9,"method":"status","unexpected":true}"#
    #expect(throws: DecodingError.self) {
      _ = try JSONDecoder().decode(AgentRPCRequest.self, from: Data(unknownKeyJSON.utf8))
    }

    let success = AgentRPCResponse.success(
      id: .int(9),
      data: .object(["tabId": .int(3)]),
      untrusted: .object(["title": .string("Example Page")]))
    let decodedSuccess = try JSONDecoder().decode(
      AgentRPCResponse.self, from: JSONEncoder().encode(success))
    #expect(decodedSuccess == success)
    #expect(decodedSuccess.ok)
    #expect(decodedSuccess.error == nil)
    #expect(decodedSuccess.untrusted?["title"]?.stringValue == "Example Page")

    let failure = AgentRPCResponse.failure(
      id: .string("req-42"),
      code: .staleRef,
      message: "Element reference is stale.",
      hint: "Run snapshot again.",
      details: ["ref": .string("e12")])
    let decodedFailure = try JSONDecoder().decode(
      AgentRPCResponse.self, from: JSONEncoder().encode(failure))
    #expect(decodedFailure == failure)
    #expect(!decodedFailure.ok)
    #expect(decodedFailure.error?.code == .staleRef)
    #expect(decodedFailure.error?.retryable == true)
    #expect(decodedFailure.error?.hint == "Run snapshot again.")
  }

  @Test func profileSummaryHierarchyRoundTrips() throws {
    let profile = AgentProfileSummary(
      id: UUID(),
      name: "Work",
      slug: "work",
      isDefault: true,
      isActive: true,
      openTabCount: 4,
      spaces: [
        AgentSpaceSummary(id: UUID(), name: "Engineering", tabCount: 4, isActive: true)
      ],
      connectedAccounts: [
        AgentConnectedAccountSummary(service: "example.com", label: "alex@example.com")
      ],
      permissionLevel: .ask,
      approvalLifetime: .always)

    let encoded = try JSONEncoder().encode(profile)
    let decoded = try JSONDecoder().decode(AgentProfileSummary.self, from: encoded)
    #expect(decoded == profile)
    #expect(decoded.permissionLevel == .ask)
    #expect(decoded.approvalLifetime == .always)

    // Backwards-compatible decode without optional permissionLevel/approvalLifetime fields.
    let legacyJSON = #"{"id":"\#(profile.id.uuidString)","name":"Work","slug":"work"}"#
    let decodedLegacy = try JSONDecoder().decode(
      AgentProfileSummary.self, from: Data(legacyJSON.utf8))
    #expect(decodedLegacy.permissionLevel == nil)
    #expect(decodedLegacy.approvalLifetime == nil)

    // AgentApprovalLifetime round-trips cleanly.
    for lifetime in AgentApprovalLifetime.allCases {
      let data = try JSONEncoder().encode(lifetime)
      #expect(try JSONDecoder().decode(AgentApprovalLifetime.self, from: data) == lifetime)
    }
  }

  @Test func aRequestBringsTheNumberOfItsConnectionBack() throws {
    let request = AgentRPCRequest(id: .int(1), method: .tabs)
    #expect(request.connectionNumber == nil)
    let answering = request.answering(AgentGreeting(connectionNumber: "42"))
    let frame = try JSONEncoder().encode(answering)
    #expect(String(decoding: frame, as: UTF8.self).contains(#""connectionNumber":"42""#))
    #expect(try JSONDecoder().decode(AgentRPCRequest.self, from: frame) == answering)
  }
}
