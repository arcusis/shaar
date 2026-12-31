// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import Security
  import Synchronization

  enum ZermPeerDenialReason: Equatable, Sendable {
    case invalidDescriptor
    case differentUser
    case missingAuditToken
    case codeLookupFailed(OSStatus)
    case requirementCreationFailed(OSStatus)
    case invalidSignature(OSStatus)
    case timedOut
  }

  enum ZermPeerVerificationResult: Equatable, Sendable {
    case allowed
    case denied(ZermPeerDenialReason)

    var isAllowed: Bool { self == .allowed }
  }

  /// Verifies that a connected Unix-domain socket peer belongs to the current user and carries a
  /// valid Developer ID signature for Zerm (`com.arcusis.zerm`, Team ID `F9Z784RA6D`).
  ///
  /// Fails closed on every system error or timeout with no weaker fallback.
  /// Release builds expose only `ZermPeerVerifier.live`, with no runtime or environment bypass.
  struct ZermPeerVerifier: Sendable {
    static let expectedBundleIdentifier = "com.arcusis.zerm"
    static let expectedTeamIdentifier = "F9Z784RA6D"
    static let defaultTimeout: Duration = .seconds(1)

    /// Exact Developer ID designated requirement matching `Resources/Signing/Published.requirement`
    /// for Zerm (`com.arcusis.zerm`) signed by Arcusis Team ID `F9Z784RA6D`.
    /// Rejects ad-hoc, unsigned, Apple Development, and third-party-signed binaries.
    static let designatedRequirement =
      #"identifier "\#(expectedBundleIdentifier)" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = \#(expectedTeamIdentifier)"#

    static let live = ZermPeerVerifier(requirement: designatedRequirement)

    private static let workerQueue = DispatchQueue(
      label: "com.arcusis.browser.zerm-peer-verifier",
      qos: .userInitiated,
      attributes: .concurrent)

    private let check: @Sendable (Int32) -> ZermPeerVerificationResult

    private init(requirement: String) {
      self.check = { fileDescriptor in
        Self.verifyPeerOffMain(fileDescriptor: fileDescriptor, requirement: requirement)
      }
    }

    #if DEBUG
      /// Test-only hook for exercising custom designated requirements (compiled out of Release).
      init(debugRequirement: String) {
        self.init(requirement: debugRequirement)
      }

      /// Test-only hook for injecting mock peer checks in unit tests (compiled out of Release).
      init(debugCheck: @escaping @Sendable (Int32) -> ZermPeerVerificationResult) {
        self.check = debugCheck
      }
    #endif

    /// Runs peer verification off the main thread with a hard timeout, failing closed with
    /// `.denied(.timedOut)` if Security.framework does not finish in time.
    func verify(
      fileDescriptor: Int32, timeout: Duration = Self.defaultTimeout
    ) async -> ZermPeerVerificationResult {
      guard fileDescriptor >= 0 else { return .denied(.invalidDescriptor) }
      let duplicated = dup(fileDescriptor)
      guard duplicated >= 0 else { return .denied(.invalidDescriptor) }
      guard fcntl(duplicated, F_SETFD, FD_CLOEXEC) == 0 else {
        close(duplicated)
        return .denied(.invalidDescriptor)
      }

      let check = self.check
      let timeoutNanoseconds = Self.nanoseconds(for: timeout)

      return await withCheckedContinuation { continuation in
        let settled = Mutex(false)
        let finish: @Sendable (ZermPeerVerificationResult) -> Void = { result in
          let shouldResume = settled.withLock { alreadySettled -> Bool in
            guard !alreadySettled else { return false }
            alreadySettled = true
            return true
          }
          if shouldResume { continuation.resume(returning: result) }
        }

        Self.workerQueue.asyncAfter(
          deadline: .now() + .nanoseconds(timeoutNanoseconds)
        ) {
          finish(.denied(.timedOut))
        }

        Self.workerQueue.async {
          defer { close(duplicated) }
          finish(check(duplicated))
        }
      }
    }

    private static func nanoseconds(for duration: Duration) -> Int {
      let components = duration.components
      let seconds = max(0, components.seconds)
      let attoseconds = max(0, components.attoseconds)
      let total =
        seconds.multipliedReportingOverflow(by: 1_000_000_000).partialValue
        + (attoseconds / 1_000_000_000)
      return Int(min(total, Int64(Int.max)))
    }

    private static func verifyPeerOffMain(
      fileDescriptor: Int32, requirement: String
    ) -> ZermPeerVerificationResult {
      guard fileDescriptor >= 0 else { return .denied(.invalidDescriptor) }

      var peerUID = uid_t.max
      var peerGID = gid_t.max
      guard getpeereid(fileDescriptor, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
        return .denied(.differentUser)
      }

      var auditToken = audit_token_t()
      var tokenLength = socklen_t(MemoryLayout<audit_token_t>.size)
      let tokenResult = withUnsafeMutableBytes(of: &auditToken) { buffer in
        getsockopt(
          fileDescriptor, SOL_LOCAL, LOCAL_PEERTOKEN, buffer.baseAddress, &tokenLength)
      }
      guard tokenResult == 0, Int(tokenLength) == MemoryLayout<audit_token_t>.size else {
        return .denied(.missingAuditToken)
      }

      let tokenData = withUnsafeBytes(of: auditToken) { Data($0) }
      let attributes: NSDictionary = [kSecGuestAttributeAudit as String: tokenData]
      var guestCode: SecCode?
      let copyStatus = SecCodeCopyGuestWithAttributes(nil, attributes, [], &guestCode)
      guard copyStatus == errSecSuccess, let guestCode else {
        return .denied(.codeLookupFailed(copyStatus))
      }

      var secRequirement: SecRequirement?
      let reqStatus = SecRequirementCreateWithString(
        requirement as CFString, [], &secRequirement)
      guard reqStatus == errSecSuccess, let secRequirement else {
        return .denied(.requirementCreationFailed(reqStatus))
      }

      var errors: Unmanaged<CFError>?
      let validityStatus = SecCodeCheckValidityWithErrors(
        guestCode, [], secRequirement, &errors)
      errors?.release()
      guard validityStatus == errSecSuccess else {
        return .denied(.invalidSignature(validityStatus))
      }

      return .allowed
    }
  }
#endif
