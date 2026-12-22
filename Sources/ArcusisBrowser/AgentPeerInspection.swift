// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import CryptoKit
  import Darwin
  import Foundation
  import Security

  // Note: Package.swift must add `.linkedLibrary("bsm")` to `ArcusisBrowser`'s `linkerSettings`
  // so `audit_token_to_euid`, `audit_token_to_ruid`, `audit_token_to_pid`, and
  // `audit_token_to_pidversion` link cleanly.

  extension AgentPeerVerifier {
    /// Inspects the current host process's code signature, distinguishing a valid Team ID,
    /// a genuinely unsigned/ad-hoc binary, and a signature lookup failure (which fails closed).
    public static func currentProcessTeamIDResolution() -> SelfTeamIDResolution {
      var selfCode: SecCode?
      let selfStatus = SecCodeCopySelf([], &selfCode)
      if selfStatus == errSecCSUnsigned {
        #if DEBUG
          return .unsignedOrAdHoc
        #else
          return .lookupFailed
        #endif
      }
      guard selfStatus == errSecSuccess, let selfCode else { return .lookupFailed }
      var staticCode: SecStaticCode?
      let staticStatus = SecCodeCopyStaticCode(selfCode, [], &staticCode)
      if staticStatus == errSecCSUnsigned {
        #if DEBUG
          return .unsignedOrAdHoc
        #else
          return .lookupFailed
        #endif
      }
      guard staticStatus == errSecSuccess, let staticCode else { return .lookupFailed }
      var infoCF: CFDictionary?
      let infoStatus = SecCodeCopySigningInformation(
        staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF)
      guard infoStatus == errSecSuccess, let info = infoCF as? [String: Any] else {
        return .lookupFailed
      }
      if let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String, !teamID.isEmpty {
        return .signed(teamID: teamID)
      }
      let flagsRaw = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
      if (flagsRaw & csAdHocFlag) != 0 {
        return .unsignedOrAdHoc
      }
      #if DEBUG
        if (flagsRaw & csLinkerSignedFlag) != 0 {
          return .unsignedOrAdHoc
        }
      #endif
      return .lookupFailed
    }

    /// Reads the current host process's Team ID from its own code signature, or `nil` when
    /// running unsigned/ad-hoc or when code-signature lookup fails.
    public static func currentProcessTeamID() -> String? {
      if case .signed(let teamID) = currentProcessTeamIDResolution() {
        return teamID
      }
      return nil
    }

    // MARK: - Live macOS Inspection

    static func executablePath(for token: audit_token_t) -> String? {
      var tokenCopy = token
      var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
      let length = buffer.withUnsafeMutableBytes { rawBuffer -> Int32 in
        guard let base = rawBuffer.baseAddress else { return 0 }
        return proc_pidpath_audittoken(&tokenCopy, base, UInt32(rawBuffer.count))
      }
      guard length > 0 else { return nil }
      let clamped = min(Int(length), buffer.count)
      return String(decoding: buffer[..<clamped], as: UTF8.self)
    }

    static func inspectCodeSignature(
      token: audit_token_t,
      pid: pid_t,
      pidVersion: Int32,
      expectedEUID: uid_t,
      expectedRUID: uid_t,
      executablePath: String?,
      ownBundlePath: String?
    ) throws -> AgentPeerCodeSignatureSnapshot {
      // Reject actively traced/debugged processes (including unsigned ones) via kernel flags.
      if isProcessTraced(pid: pid) {
        throw AgentPeerVerificationError.peerDebugged
      }

      let tokenData = withUnsafeBytes(of: token) { Data($0) }
      let attributes: [CFString: Any] = [kSecGuestAttributeAudit: tokenData]

      var guestCode: SecCode?
      let guestStatus = SecCodeCopyGuestWithAttributes(
        nil, attributes as CFDictionary, [], &guestCode)
      guard guestStatus == errSecSuccess, let guestCode else {
        throw AgentPeerVerificationError.codeSignatureQueryFailed(guestStatus)
      }

      // Check `anchor apple generic` FIRST (strictly offline: no network OCSP/CRL fetches).
      var hasAppleGenericAnchor = false
      let anchorRequirement = makeAppleGenericAnchorRequirement()
      let validityStatus: OSStatus
      if let anchorRequirement {
        let anchorStatus = SecCodeCheckValidity(guestCode, [.noNetworkAccess], anchorRequirement)
        if anchorStatus == errSecSuccess {
          hasAppleGenericAnchor = true
          validityStatus = errSecSuccess
        } else if anchorStatus == errSecCSReqFailed {
          validityStatus = SecCodeCheckValidity(guestCode, [.noNetworkAccess], nil)
        } else {
          validityStatus = anchorStatus
        }
      } else {
        validityStatus = SecCodeCheckValidity(guestCode, [.noNetworkAccess], nil)
      }

      if validityStatus == errSecCSUnsigned {
        let dynamicStatus = try readDynamicStatus(of: guestCode)
        if dynamicStatus.contains(.debugged) {
          throw AgentPeerVerificationError.peerDebugged
        }
        let launcherName =
          isCLIWrapperCandidate(
            signingID: nil, executablePath: executablePath, ownBundlePath: ownBundlePath)
          ? resolveLauncherDisplayName(
            startingAt: pid, expectedEUID: expectedEUID, expectedRUID: expectedRUID)
          : nil
        return AgentPeerCodeSignatureSnapshot(
          pid: pid,
          pidVersion: pidVersion,
          executablePath: executablePath,
          isSigned: false,
          isSignatureValid: false,
          isDynamicValid: false,
          isDebugged: false,
          isAdHoc: true,
          isLinkerSigned: false,
          isApplePlatformBinary: false,
          hasHardenedRuntime: false,
          hasAppleGenericAnchor: false,
          launcherDisplayName: launcherName
        )
      }
      guard validityStatus == errSecSuccess else {
        throw AgentPeerVerificationError.codeSignatureInvalid(validityStatus)
      }

      // Dynamic status must be checked on the live SecCode (not SecStaticCode).
      let dynamicStatus = try readDynamicStatus(of: guestCode)
      if dynamicStatus.contains(.debugged) {
        throw AgentPeerVerificationError.peerDebugged
      }
      guard dynamicStatus.contains(.valid) else {
        throw AgentPeerVerificationError.dynamicStatusInvalid(dynamicStatus.rawValue)
      }

      let liveRaw = dynamicStatus.rawValue
      let liveHasRuntime = (liveRaw & csRuntimeFlag) != 0
      let liveHasGetTaskAllow = (liveRaw & csGetTaskAllowFlag) != 0
      let liveIsAdHoc = (liveRaw & csAdHocFlag) != 0
      let liveIsLinkerSigned = (liveRaw & csLinkerSignedFlag) != 0
      let isApplePlatformBinary = (liveRaw & csPlatformBinaryFlag) != 0

      var staticCode: SecStaticCode?
      let staticStatus = SecCodeCopyStaticCode(guestCode, [], &staticCode)
      guard staticStatus == errSecSuccess, let staticCode else {
        throw AgentPeerVerificationError.codeSignatureQueryFailed(staticStatus)
      }

      var infoCF: CFDictionary?
      let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
      let infoStatus = SecCodeCopySigningInformation(staticCode, infoFlags, &infoCF)
      guard infoStatus == errSecSuccess, let info = infoCF as? [String: Any] else {
        throw AgentPeerVerificationError.codeSignatureQueryFailed(infoStatus)
      }

      let signingID = info[kSecCodeInfoIdentifier as String] as? String
      let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
      let cdHashHex = (info[kSecCodeInfoUnique as String] as? Data).map(hexEncode)
      let requirementHashHex = extractRequirementHashHex(from: info)

      let flagsRaw = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
      let combinedFlags = flagsRaw | liveRaw
      let signatureFlags = SecCodeSignatureFlags(rawValue: flagsRaw)
      let isAdHoc = signatureFlags.contains(.adhoc) || liveIsAdHoc
      let isLinkerSigned = ((flagsRaw & csLinkerSignedFlag) != 0) || liveIsLinkerSigned
      if (combinedFlags & csInvalidAllowedFlag) != 0 {
        throw AgentPeerVerificationError.dynamicStatusInvalid(combinedFlags)
      }
      if !isAdHoc && !isLinkerSigned && (combinedFlags & csGetTaskAllowFlag) != 0 {
        throw AgentPeerVerificationError.dynamicStatusInvalid(combinedFlags)
      }
      // Require BOTH static CS_RUNTIME and live process CS_RUNTIME flags.
      let hasHardenedRuntime = signatureFlags.contains(.runtime) && liveHasRuntime
      let effectiveAppleGenericAnchor = hasAppleGenericAnchor && !isAdHoc && !isLinkerSigned

      var dangerous = Set<String>()
      if liveHasGetTaskAllow {
        dangerous.insert("com.apple.security.get-task-allow")
      }
      if let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] {
        for key in dangerousEntitlementKeys {
          if let value = entitlements[key], isTruthyEntitlement(value) {
            dangerous.insert(key)
          }
        }
      } else if info[kSecCodeInfoEntitlements as String] != nil {
        // Entitlements blob exists but could not be decoded as a dictionary; refuse persistent trust.
        dangerous.insert("unparsed-entitlements")
      }

      let plist = info[kSecCodeInfoPList as String] as? [String: Any]
      let bundleDisplayName =
        (plist?["CFBundleDisplayName"] as? String) ?? (plist?["CFBundleName"] as? String)
      let bundlePackageType = plist?["CFBundlePackageType"] as? String

      let launcherDisplayName =
        isCLIWrapperCandidate(
          signingID: signingID, executablePath: executablePath, ownBundlePath: ownBundlePath)
        ? resolveLauncherDisplayName(
          startingAt: pid, expectedEUID: expectedEUID, expectedRUID: expectedRUID)
        : nil

      return AgentPeerCodeSignatureSnapshot(
        pid: pid,
        pidVersion: pidVersion,
        executablePath: executablePath,
        signingID: signingID,
        teamID: teamID,
        cdHashHex: cdHashHex,
        requirementHashHex: requirementHashHex,
        isSigned: signingID != nil,
        isSignatureValid: true,
        isDynamicValid: true,
        isDebugged: false,
        isAdHoc: isAdHoc,
        isLinkerSigned: isLinkerSigned,
        isApplePlatformBinary: isApplePlatformBinary,
        hasHardenedRuntime: hasHardenedRuntime,
        hasAppleGenericAnchor: effectiveAppleGenericAnchor,
        dangerousEntitlements: dangerous,
        bundleDisplayName: bundleDisplayName,
        bundlePackageType: bundlePackageType,
        launcherDisplayName: launcherDisplayName
      )
    }

    static func readDynamicStatus(of code: SecCode) throws -> SecCodeStatus {
      var dynamicCF: CFDictionary?
      // Per Security/SecCode.h, kSecCSDynamicInformation requires passing the running SecCode
      // handle through SecCodeCopySigningInformation.
      let status = SecCodeCopySigningInformation(
        unsafeBitCast(code, to: SecStaticCode.self),
        SecCSFlags(rawValue: kSecCSDynamicInformation),
        &dynamicCF
      )
      guard status == errSecSuccess,
        let info = dynamicCF as? [String: Any],
        let statusRaw = (info[kSecCodeInfoStatus as String] as? NSNumber)?.uint32Value
      else {
        throw AgentPeerVerificationError.dynamicStatusUnavailable(status)
      }
      return SecCodeStatus(rawValue: statusRaw)
    }

    static func makeAppleGenericAnchorRequirement() -> SecRequirement? {
      var requirement: SecRequirement?
      let status = SecRequirementCreateWithString(
        "anchor apple generic" as CFString, [], &requirement)
      guard status == errSecSuccess else { return nil }
      return requirement
    }

    static func extractRequirementHashHex(from info: [String: Any]) -> String? {
      if let rawRequirement = info[kSecCodeInfoDesignatedRequirement as String],
        CFGetTypeID(rawRequirement as CFTypeRef) == SecRequirementGetTypeID()
      {
        let requirement = unsafeBitCast(rawRequirement as CFTypeRef, to: SecRequirement.self)
        var dataCF: CFData?
        if SecRequirementCopyData(requirement, [], &dataCF) == errSecSuccess,
          let data = dataCF as Data?, !data.isEmpty
        {
          return sha256Hex(data)
        }
      }
      if let text = info[kSecCodeInfoRequirements as String] as? String, !text.isEmpty {
        return sha256Hex(Data(text.utf8))
      }
      return nil
    }

    static func isTruthyEntitlement(_ value: Any) -> Bool {
      if let boolValue = value as? Bool { return boolValue }
      if let numberValue = value as? NSNumber { return numberValue.boolValue }
      return true
    }

    /// Returns `true` if the kernel reports the process is currently traced/debugged.
    static func isProcessTraced(pid: pid_t) -> Bool {
      if let bsdInfo = readBSDInfo(pid: pid) {
        if (bsdInfo.pbi_flags & UInt32(PROC_FLAG_TRACED)) != 0 {
          return true
        }
      }
      var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
      var procInfo = kinfo_proc()
      var size = MemoryLayout<kinfo_proc>.size
      let rc = mib.withUnsafeMutableBufferPointer { mibPtr in
        Darwin.sysctl(mibPtr.baseAddress, UInt32(mibPtr.count), &procInfo, &size, nil, 0)
      }
      guard rc == 0, size == MemoryLayout<kinfo_proc>.size else { return true }
      return (procInfo.kp_proc.p_flag & P_TRACED) != 0
    }

    /// Walks process ancestry purely for informational launcher display context on `.cliWrapper`.
    /// This value is NEVER used as an authorization primitive or peer identity key.
    static func resolveLauncherDisplayName(
      startingAt childPID: pid_t,
      expectedEUID: uid_t,
      expectedRUID: uid_t
    ) -> String? {
      guard var childInfo = readBSDInfo(pid: childPID),
        childInfo.pbi_uid == expectedEUID,
        childInfo.pbi_ruid == expectedRUID
      else {
        return nil
      }
      var currentPID = childPID
      var visited: Set<pid_t> = [childPID]
      var firstParentBasename: String?

      for _ in 0..<maxAncestorHops {
        let parentPID = pid_t(childInfo.pbi_ppid)
        guard parentPID > 1, parentPID != currentPID, !visited.contains(parentPID) else {
          break
        }
        guard let parentInfo = readBSDInfo(pid: parentPID) else { break }

        // Require same-user ownership and non-exiting state to avoid crossing privilege boundaries.
        guard parentInfo.pbi_uid == expectedEUID,
          parentInfo.pbi_ruid == expectedRUID,
          (parentInfo.pbi_flags & UInt32(PROC_FLAG_INEXIT)) == 0
        else {
          break
        }

        // Guard against PID reuse: parent must have started no later than its child.
        guard
          parentInfo.pbi_start_tvsec < childInfo.pbi_start_tvsec
            || (parentInfo.pbi_start_tvsec == childInfo.pbi_start_tvsec
              && parentInfo.pbi_start_tvusec <= childInfo.pbi_start_tvusec)
        else {
          break
        }

        visited.insert(parentPID)
        if let path = executablePath(forPID: parentPID) {
          // Re-verify parent metadata after proc_pidpath to close PID-reuse TOCTOU windows.
          guard let verifiedParent = readBSDInfo(pid: parentPID),
            verifiedParent.pbi_uid == parentInfo.pbi_uid,
            verifiedParent.pbi_ruid == parentInfo.pbi_ruid,
            verifiedParent.pbi_start_tvsec == parentInfo.pbi_start_tvsec,
            verifiedParent.pbi_start_tvusec == parentInfo.pbi_start_tvusec,
            verifiedParent.pbi_ppid == parentInfo.pbi_ppid
          else {
            break
          }

          let basename = URL(fileURLWithPath: path).lastPathComponent
          if let sanitized = sanitizeOptionalDisplayName(programName(forExecutablePath: path)) {
            if firstParentBasename == nil {
              firstParentBasename = sanitized
            }
            if !intermediateShellNames.contains(basename.lowercased()) {
              return sanitized
            }
          }
        }

        currentPID = parentPID
        childInfo = parentInfo
      }

      return firstParentBasename
    }

    static func readBSDInfo(pid: pid_t) -> proc_bsdinfo? {
      var info = proc_bsdinfo()
      let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.size)
      let actualSize = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expectedSize)
      guard actualSize == expectedSize else { return nil }
      return info
    }

    static func executablePath(forPID pid: pid_t) -> String? {
      var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
      let length = buffer.withUnsafeMutableBytes { rawBuffer -> Int32 in
        guard let base = rawBuffer.baseAddress else { return 0 }
        return proc_pidpath(pid, base, UInt32(rawBuffer.count))
      }
      guard length > 0 else { return nil }
      let clamped = min(Int(length), buffer.count)
      return String(decoding: buffer[..<clamped], as: UTF8.self)
    }

    static func sha256Hex(_ data: Data) -> String {
      let digest = SHA256.hash(data: data)
      return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func hexEncode(_ data: Data) -> String {
      data.map { String(format: "%02x", $0) }.joined()
    }
  }
#endif
