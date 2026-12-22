// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Darwin.bsm.libbsm
import Foundation
import Security
import ShaarAgentProtocol

/// Code-signature and dynamic security attributes extracted from a connected server audit token.
public struct VerifiedPeerCodeSignature: Equatable, Sendable {
  public static let disallowedInjectionEntitlements: Set<String> = [
    "com.apple.security.get-task-allow",
    "com.apple.security.cs.allow-dyld-environment-variables",
    "com.apple.security.cs.disable-library-validation",
    "com.apple.security.cs.disable-executable-page-protection",
    "com.apple.security.cs.allow-unsigned-executable-memory",
  ]

  public let signingIdentifier: String?
  public let teamIdentifier: String?
  public let isValid: Bool
  public let isDebugged: Bool
  public let hasHardenedRuntime: Bool
  public let hasLibraryValidation: Bool
  public let hasGetTaskAllowFlag: Bool
  public let hasInvalidAllowedFlag: Bool
  public let isAdHoc: Bool
  public let injectionEntitlements: Set<String>
  public let meetsAppleTrustAnchor: Bool
  public let executablePath: String?

  public init(
    signingIdentifier: String?,
    teamIdentifier: String?,
    isValid: Bool,
    isDebugged: Bool = false,
    hasHardenedRuntime: Bool = true,
    hasLibraryValidation: Bool = true,
    hasGetTaskAllowFlag: Bool = false,
    hasInvalidAllowedFlag: Bool = false,
    isAdHoc: Bool = false,
    injectionEntitlements: Set<String> = [],
    meetsAppleTrustAnchor: Bool = true,
    executablePath: String? = nil
  ) {
    self.signingIdentifier = signingIdentifier
    self.teamIdentifier = teamIdentifier
    self.isValid = isValid
    self.isDebugged = isDebugged
    self.hasHardenedRuntime = hasHardenedRuntime
    self.hasLibraryValidation = hasLibraryValidation
    self.hasGetTaskAllowFlag = hasGetTaskAllowFlag
    self.hasInvalidAllowedFlag = hasInvalidAllowedFlag
    self.isAdHoc = isAdHoc
    self.injectionEntitlements = injectionEntitlements
    self.meetsAppleTrustAnchor = meetsAppleTrustAnchor
    self.executablePath = executablePath
  }
}

/// Self-process code-signing identity used for self-anchored mutual authentication.
///
/// When the CLI binary itself is Developer-ID-signed (or if `SecCodeCopySelf` fails), this
/// identity fails closed and never authorizes an ad-hoc server fallback.
public struct SelfCodeIdentity: Equatable, Sendable {
  public let isValid: Bool
  public let isAdHoc: Bool
  public let teamIdentifier: String?
  public let executablePath: String?
  public let signingIdentifier: String?
  public let bundleExecutableName: String?

  public init(
    isValid: Bool,
    isAdHoc: Bool,
    teamIdentifier: String?,
    executablePath: String?,
    signingIdentifier: String? = nil,
    bundleExecutableName: String? = nil
  ) {
    self.isValid = isValid
    self.isAdHoc = isAdHoc
    self.teamIdentifier = teamIdentifier
    self.executablePath = executablePath
    self.signingIdentifier = signingIdentifier
    self.bundleExecutableName = bundleExecutableName
  }

  /// Fail-closed sentinel returned whenever `SecCodeCopySelf` cannot be inspected.
  public static let failed = SelfCodeIdentity(
    isValid: false,
    isAdHoc: false,
    teamIdentifier: nil,
    executablePath: nil)

  /// True if and only if the running CLI binary itself is validly ad-hoc signed with no Team ID.
  public var isAdHocWithoutTeamIdentifier: Bool {
    isValid && isAdHoc && (teamIdentifier == nil || teamIdentifier!.isEmpty)
  }

  /// Returns `<sameBundleRoot>/Contents/MacOS/ArcusisBrowser` if and only if the CLI binary
  /// resides at `<sameBundleRoot>.app/Contents/MacOS/shaar`.
  public var expectedSiblingServerExecutablePath: String? {
    guard let executablePath else { return nil }
    return Self.siblingServerExecutablePath(forCLIExecutablePath: executablePath)
  }

  /// Returns `<sameBundleRoot>/Contents/MacOS/<bundleExecutableName>` for a bundled ad-hoc CLI
  /// when `bundleExecutableName` is a validated single executable filename other than `shaar`.
  public var expectedSiblingBundleExecutablePath: String? {
    guard let executablePath, let bundleExecutableName else { return nil }
    return Self.siblingBundleExecutablePath(
      forCLIExecutablePath: executablePath, executableName: bundleExecutableName)
  }

  /// Computes `<sameBundleRoot>/Contents/MacOS/ArcusisBrowser` if and only if
  /// `canonicalCLIPath` ends with `"/Contents/MacOS/shaar"` inside a `.app` bundle.
  public static func siblingServerExecutablePath(
    forCLIExecutablePath canonicalCLIPath: String
  ) -> String? {
    siblingBundleExecutablePath(
      forCLIExecutablePath: canonicalCLIPath, executableName: "ArcusisBrowser")
  }

  /// Computes `<sameBundleRoot>/Contents/MacOS/<executableName>` if and only if
  /// `canonicalCLIPath` ends with `"/Contents/MacOS/shaar"` inside a `.app` bundle and
  /// `executableName` is a single safe filename other than `shaar`.
  public static func siblingBundleExecutablePath(
    forCLIExecutablePath canonicalCLIPath: String,
    executableName: String
  ) -> String? {
    guard let bundleRoot = bundleRoot(forCLIExecutablePath: canonicalCLIPath),
      isValidBundleExecutableName(executableName)
    else {
      return nil
    }
    return "\(bundleRoot)/Contents/MacOS/\(executableName)"
  }

  fileprivate static func bundleRoot(forCLIExecutablePath canonicalCLIPath: String) -> String? {
    let suffix = "/Contents/MacOS/shaar"
    guard !canonicalCLIPath.isEmpty,
      canonicalCLIPath.hasPrefix("/"),
      canonicalCLIPath.hasSuffix(suffix)
    else {
      return nil
    }
    let root = String(canonicalCLIPath.dropLast(suffix.count))
    guard !root.isEmpty else { return nil }
    let bundleName = URL(fileURLWithPath: root).lastPathComponent
    guard bundleName.hasSuffix(".app"), bundleName.count > 4 else {
      return nil
    }
    return root
  }

  fileprivate static func isValidBundleExecutableName(_ name: String) -> Bool {
    !name.isEmpty && !name.contains("/") && !name.utf8.contains(0)
      && name != "." && name != ".." && name != "shaar"
  }
}

/// Injectable provider for the running CLI's own code signature (for self-anchored mutual auth).
public protocol SelfCodeSignatureProvider: Sendable {
  func currentSelfIdentity() -> SelfCodeIdentity
}

/// Production provider inspecting the running CLI binary via `SecCodeCopySelf` and `proc_pidpath`.
public struct SecurityFrameworkSelfCodeSignatureProvider: SelfCodeSignatureProvider, Sendable {
  public init() {}

  public func currentSelfIdentity() -> SelfCodeIdentity {
    var selfCode: SecCode?
    guard SecCodeCopySelf(SecCSFlags(), &selfCode) == errSecSuccess, let code = selfCode else {
      return .failed
    }

    let validityFlags = SecCSFlags(rawValue: SecCSFlags.noNetworkAccess.rawValue)
    guard SecCodeCheckValidity(code, validityFlags, nil) == errSecSuccess else {
      return .failed
    }

    var infoRef: CFDictionary?
    let infoFlags = SecCSFlags(
      rawValue: UInt32(kSecCSSigningInformation) | UInt32(kSecCSDynamicInformation))
    guard
      SecCodeCopySigningInformation(
        unsafeBitCast(code, to: SecStaticCode.self), infoFlags, &infoRef) == errSecSuccess,
      let info = infoRef as? [String: Any],
      let statusNumber = info[kSecCodeInfoStatus as String] as? NSNumber,
      let flagsNumber = info[kSecCodeInfoFlags as String] as? NSNumber
    else {
      return .failed
    }

    let dynamicStatus = statusNumber.uint32Value
    let staticFlags = flagsNumber.uint32Value
    let combinedFlags = staticFlags | dynamicStatus

    let isValid = (dynamicStatus & SecCodeStatus.valid.rawValue) != 0
    let isAdHoc = (combinedFlags & SecCodeSignatureFlags.adhoc.rawValue) != 0
    let rawTeamID = info[kSecCodeInfoTeamIdentifier as String] as? String
    let teamIdentifier = (rawTeamID?.isEmpty == false) ? rawTeamID : nil
    let rawSigningID = info[kSecCodeInfoIdentifier as String] as? String
    let signingIdentifier = (rawSigningID?.isEmpty == false) ? rawSigningID : nil

    let canonicalSelfPath = Self.currentProcessCanonicalExecutablePath(info: info)
    let bundleExecutableName: String?
    if isValid, isAdHoc, teamIdentifier == nil,
      signingIdentifier
        == "\(ShaarServerIdentityVerifier.Policy.verificationSigningIdentifier).cli",
      let canonicalSelfPath
    {
      bundleExecutableName = Self.readAdHocVerificationBundleExecutableName(
        forCLIExecutablePath: canonicalSelfPath)
    } else {
      bundleExecutableName = nil
    }

    return SelfCodeIdentity(
      isValid: isValid,
      isAdHoc: isAdHoc,
      teamIdentifier: teamIdentifier,
      executablePath: canonicalSelfPath,
      signingIdentifier: signingIdentifier,
      bundleExecutableName: bundleExecutableName)
  }

  private static func readAdHocVerificationBundleExecutableName(
    forCLIExecutablePath canonicalCLIPath: String
  ) -> String? {
    guard let bundleRoot = SelfCodeIdentity.bundleRoot(forCLIExecutablePath: canonicalCLIPath)
    else {
      return nil
    }
    let infoPlistPath = "\(bundleRoot)/Contents/Info.plist"
    let fd = Darwin.open(infoPlistPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { _ = Darwin.close(fd) }

    var st = stat()
    guard Darwin.fstat(fd, &st) == 0,
      (st.st_mode & S_IFMT) == S_IFREG,
      st.st_size > 0,
      st.st_size <= 1_048_576
    else {
      return nil
    }
    var bytes = [UInt8](repeating: 0, count: Int(st.st_size))
    var totalRead = 0
    while totalRead < bytes.count {
      let chunk = bytes.withUnsafeMutableBytes { rawBuffer -> Int in
        guard let base = rawBuffer.baseAddress else { return -1 }
        return Darwin.read(fd, base.advanced(by: totalRead), rawBuffer.count - totalRead)
      }
      if chunk > 0 {
        totalRead += chunk
      } else if chunk == 0 {
        break
      } else if errno == EINTR {
        continue
      } else {
        return nil
      }
    }
    guard totalRead == bytes.count,
      let plist = try? PropertyListSerialization.propertyList(
        from: Data(bytes), options: [], format: nil) as? [String: Any],
      let bundleID = plist["CFBundleIdentifier"] as? String,
      bundleID == ShaarServerIdentityVerifier.Policy.verificationSigningIdentifier,
      let execName = plist["CFBundleExecutable"] as? String,
      SelfCodeIdentity.isValidBundleExecutableName(execName)
    else {
      return nil
    }
    let expectedSibling = "\(bundleRoot)/Contents/MacOS/\(execName)"
    guard
      SecurityFrameworkCodeSignatureInspector.canonicalRealPath(expectedSibling)
        == expectedSibling
    else {
      return nil
    }
    return execName
  }

  private static func currentProcessCanonicalExecutablePath(info: [String: Any]) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let length = proc_pidpath(Darwin.getpid(), &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    let procPath = buffer.withUnsafeBufferPointer { ptr -> String? in
      guard let base = ptr.baseAddress else { return nil }
      return String(cString: base)
    }
    guard let procPath,
      let canonicalProcPath = SecurityFrameworkCodeSignatureInspector.canonicalRealPath(procPath)
    else {
      return nil
    }
    if let rawMainExec = info[kSecCodeInfoMainExecutable as String] {
      guard let signedURL = rawMainExec as? URL,
        let canonicalSignedPath = SecurityFrameworkCodeSignatureInspector.canonicalRealPath(
          signedURL.path),
        canonicalSignedPath == canonicalProcPath
      else {
        return nil
      }
    }
    return canonicalProcPath
  }
}

/// Injectable Security.framework inspector so mutual server verification is unit-testable.
public protocol CodeSignatureInspector: Sendable {
  func inspect(
    auditToken: audit_token_t,
    policy: ShaarServerIdentityVerifier.Policy,
    selfIdentity: SelfCodeIdentity
  ) throws -> VerifiedPeerCodeSignature
}

/// Production Security.framework inspector verifying running peer code via `SecCode` dynamic APIs.
public struct SecurityFrameworkCodeSignatureInspector: CodeSignatureInspector, Sendable {
  /// Kernel CS_GET_TASK_ALLOW status bit (`0x00000004`).
  private static let csGetTaskAllowBit: UInt32 = 0x0000_0004
  /// Kernel CS_FORCED_LV status bit (`0x00000010`), set dynamically by `codesign --options runtime`.
  public static let csForcedLVBit: UInt32 = 0x0000_0010
  /// Kernel CS_INVALID_ALLOWED status bit (`0x00000020`).
  private static let csInvalidAllowedBit: UInt32 = 0x0000_0020

  /// Returns `true` when dynamic kernel status indicates active library validation via either
  /// `CS_REQUIRE_LV` (`0x2000`) or `CS_FORCED_LV` (`0x0010`, set by hardened runtime).
  public static func hasDynamicLibraryValidation(dynamicStatus: UInt32) -> Bool {
    (dynamicStatus & (SecCodeSignatureFlags.libraryValidation.rawValue | csForcedLVBit)) != 0
  }

  public init() {}

  /// Builds the explicit Apple Developer ID trust anchor `SecRequirement` string pinned to `policy`.
  public static func appleTrustRequirementString(
    for policy: ShaarServerIdentityVerifier.Policy
  ) throws -> String {
    guard isSafeRequirementIdentifier(policy.expectedSigningIdentifier),
      isSafeRequirementIdentifier(policy.expectedTeamIdentifier)
    else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Invalid signing or team identifier in server verification policy.")
    }
    return "anchor apple generic and identifier \"\(policy.expectedSigningIdentifier)\" "
      + "and certificate leaf[subject.OU] = \"\(policy.expectedTeamIdentifier)\" "
      + "and certificate 1[field.1.2.840.113635.100.6.2.6] "
      + "and certificate leaf[field.1.2.840.113635.100.6.1.13]"
  }

  public func inspect(
    auditToken: audit_token_t,
    policy: ShaarServerIdentityVerifier.Policy,
    selfIdentity: SelfCodeIdentity
  ) throws -> VerifiedPeerCodeSignature {
    var token = auditToken
    let tokenData = withUnsafeBytes(of: &token) { Data($0) }
    let attributes: [CFString: Any] = [kSecGuestAttributeAudit: tokenData as CFData]

    var guestCode: SecCode?
    let guestStatus = SecCodeCopyGuestWithAttributes(
      nil, attributes as CFDictionary, SecCSFlags(), &guestCode)
    guard guestStatus == errSecSuccess, let code = guestCode else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Unable to resolve server code object from peer audit token (OSStatus \(guestStatus)).")
    }

    // Validate static integrity and dynamic CS_VALID status strictly offline (no network I/O).
    let validityFlags = SecCSFlags(rawValue: SecCSFlags.noNetworkAccess.rawValue)
    let requirementString = try Self.appleTrustRequirementString(for: policy)
    var requirementRef: SecRequirement?
    let reqStatus = SecRequirementCreateWithString(
      requirementString as CFString, SecCSFlags(), &requirementRef)
    guard reqStatus == errSecSuccess, let appleRequirement = requirementRef else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Failed to construct Apple Developer ID trust requirement (OSStatus \(reqStatus)).")
    }

    let meetsAppleTrustAnchor: Bool
    let canTryAdHocPeer =
      policy.allowAdHocWithoutTeamIdentifier || selfIdentity.isAdHocWithoutTeamIdentifier

    let anchorStatus = SecCodeCheckValidity(code, validityFlags, appleRequirement)
    if anchorStatus == errSecSuccess {
      meetsAppleTrustAnchor = true
    } else if canTryAdHocPeer {
      // Case B (ad-hoc CLI) or explicit test policy: still verify offline CS_VALID integrity.
      let baseValidityStatus = SecCodeCheckValidity(code, validityFlags, nil)
      guard baseValidityStatus == errSecSuccess else {
        throw ShaarSocketClientError.serverVerificationFailed(
          "Server code signature validity check failed (OSStatus \(baseValidityStatus)).")
      }
      meetsAppleTrustAnchor = false
    } else {
      // Case A (Developer ID CLI or SecCodeCopySelf failure): fail closed, zero ad-hoc fallback.
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server code signature failed Apple Developer ID trust requirement (OSStatus \(anchorStatus))."
      )
    }

    // Query both signing info (Team ID, entitlements, flags) and dynamic status (CS_VALID,
    // CS_DEBUGGED, CS_RUNTIME, CS_REQUIRE_LV).
    var infoRef: CFDictionary?
    let infoFlags = SecCSFlags(
      rawValue: UInt32(kSecCSSigningInformation) | UInt32(kSecCSDynamicInformation))
    let infoStatus = SecCodeCopySigningInformation(
      unsafeBitCast(code, to: SecStaticCode.self), infoFlags, &infoRef)
    guard infoStatus == errSecSuccess, let info = infoRef as? [String: Any] else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Unable to read server signing and dynamic status information (OSStatus \(infoStatus)).")
    }

    guard let dynamicStatusNumber = info[kSecCodeInfoStatus as String] as? NSNumber else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server dynamic code-signing status is missing.")
    }
    guard let staticFlagsNumber = info[kSecCodeInfoFlags as String] as? NSNumber else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server static code-signing flags are missing.")
    }

    let entitlements = try Self.extractEntitlementsDictionary(from: info)
    let presentInjectionEntitlements = Self.extractInjectionEntitlements(from: entitlements)

    let dynamicStatus = dynamicStatusNumber.uint32Value
    let staticFlags = staticFlagsNumber.uint32Value
    let combinedFlags = staticFlags | dynamicStatus

    let isValid = (dynamicStatus & SecCodeStatus.valid.rawValue) != 0
    let isDebugged = (dynamicStatus & SecCodeStatus.debugged.rawValue) != 0
    let hasHardenedRuntime = (dynamicStatus & SecCodeSignatureFlags.runtime.rawValue) != 0
    let hasLibraryValidation = Self.hasDynamicLibraryValidation(dynamicStatus: dynamicStatus)
    let hasGetTaskAllowFlag = (combinedFlags & Self.csGetTaskAllowBit) != 0
    let hasInvalidAllowedFlag = (combinedFlags & Self.csInvalidAllowedBit) != 0
    let isAdHoc = (combinedFlags & SecCodeSignatureFlags.adhoc.rawValue) != 0

    let signingIdentifier = info[kSecCodeInfoIdentifier as String] as? String
    let teamIdentifier = info[kSecCodeInfoTeamIdentifier as String] as? String
    let peerExecutablePath = Self.canonicalExecutablePath(from: info, auditToken: auditToken)

    return VerifiedPeerCodeSignature(
      signingIdentifier: signingIdentifier,
      teamIdentifier: teamIdentifier,
      isValid: isValid,
      isDebugged: isDebugged,
      hasHardenedRuntime: hasHardenedRuntime,
      hasLibraryValidation: hasLibraryValidation,
      hasGetTaskAllowFlag: hasGetTaskAllowFlag,
      hasInvalidAllowedFlag: hasInvalidAllowedFlag,
      isAdHoc: isAdHoc,
      injectionEntitlements: presentInjectionEntitlements,
      meetsAppleTrustAnchor: meetsAppleTrustAnchor,
      executablePath: peerExecutablePath)
  }

  /// Extracts the parsed entitlements dictionary, failing closed if raw `kSecCodeInfoEntitlements`
  /// is present without a parseable `kSecCodeInfoEntitlementsDict`.
  public static func extractEntitlementsDictionary(
    from info: [String: Any]
  ) throws -> [String: Any] {
    if info[kSecCodeInfoEntitlements as String] != nil {
      guard let parsed = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else {
        throw ShaarSocketClientError.serverVerificationFailed(
          "Server code signature contains unparseable entitlements.")
      }
      return parsed
    }
    return info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
  }

  /// Extracts any truthy injection-enabling entitlements from a code-signature dictionary.
  public static func extractInjectionEntitlements(
    from entitlements: [String: Any]
  ) -> Set<String> {
    var matched: Set<String> = []
    for key in VerifiedPeerCodeSignature.disallowedInjectionEntitlements {
      guard let rawValue = entitlements[key] else { continue }
      if let boolValue = rawValue as? Bool {
        if boolValue { matched.insert(key) }
      } else if let numberValue = rawValue as? NSNumber {
        if numberValue.boolValue { matched.insert(key) }
      } else {
        // Treat unexpected non-false entitlement values conservatively as present.
        matched.insert(key)
      }
    }
    return matched
  }

  private static func isSafeRequirementIdentifier(_ value: String) -> Bool {
    guard !value.isEmpty else { return false }
    for scalar in value.unicodeScalars {
      let isAllowed =
        (scalar.value >= 0x30 && scalar.value <= 0x39)
        || (scalar.value >= 0x41 && scalar.value <= 0x5A)
        || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        || scalar == "."
        || scalar == "-"
        || scalar == "_"
      if !isAllowed {
        return false
      }
    }
    return true
  }

  private static func canonicalExecutablePath(
    from info: [String: Any], auditToken: audit_token_t
  ) -> String? {
    var token = auditToken
    var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let length = proc_pidpath_audittoken(&token, &pathBuffer, UInt32(pathBuffer.count))
    guard length > 0 else { return nil }
    let kernelProcPath = pathBuffer.withUnsafeBufferPointer { ptr -> String? in
      guard let base = ptr.baseAddress else { return nil }
      return String(cString: base)
    }
    guard let kernelProcPath,
      let canonicalKernelPath = canonicalRealPath(kernelProcPath)
    else {
      return nil
    }
    if let rawMainExec = info[kSecCodeInfoMainExecutable as String] {
      guard let signedExecURL = rawMainExec as? URL,
        let canonicalSignedPath = canonicalRealPath(signedExecURL.path),
        canonicalSignedPath == canonicalKernelPath
      else {
        return nil
      }
    }
    return canonicalKernelPath
  }

  fileprivate static func canonicalRealPath(_ path: String) -> String? {
    guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
    guard let pointer = Darwin.realpath(path, nil) else { return nil }
    defer { Darwin.free(pointer) }
    let resolved = String(cString: pointer)
    return resolved.isEmpty ? nil : resolved
  }
}

/// Checks who is on the other side of a connection, before anything is sent.
public protocol ServerPeerVerifier: Sendable {
  /// The process that was checked. The caller has to make sure that this process also answers.
  func verifyConnectedServer(socketFD: Int32) throws -> audit_token_t
}

/// Mutual peer-identity verifier checking `LOCAL_PEERTOKEN` ruid/euid and channel-pinned Shaar code signature.
public struct ShaarServerIdentityVerifier: ServerPeerVerifier, Sendable {
  /// Code-signature policy enforced on the connected Shaar host process.
  public struct Policy: Equatable, Sendable {
    public static let stableSigningIdentifier: String = "com.arcusis.browser"
    public static let previewSigningIdentifier: String = "com.arcusis.browser.engine-preview"
    public static let verificationSigningIdentifier: String = "com.arcusis.browser.verification"
    public static let defaultTeamIdentifier: String = "F9Z784RA6D"

    public let expectedSigningIdentifier: String
    public let expectedTeamIdentifier: String
    public let allowAdHocWithoutTeamIdentifier: Bool
    public let allowStandaloneAdHocCLI: Bool

    #if DEBUG
      public static let defaultAllowStandaloneAdHocCLI: Bool = true
    #else
      public static let defaultAllowStandaloneAdHocCLI: Bool = false
    #endif

    public init(
      expectedSigningIdentifier: String,
      expectedTeamIdentifier: String = Policy.defaultTeamIdentifier,
      allowAdHocWithoutTeamIdentifier: Bool = false,
      allowStandaloneAdHocCLI: Bool = false
    ) {
      self.expectedSigningIdentifier = expectedSigningIdentifier
      self.expectedTeamIdentifier = expectedTeamIdentifier
      self.allowAdHocWithoutTeamIdentifier = allowAdHocWithoutTeamIdentifier
      self.allowStandaloneAdHocCLI = allowStandaloneAdHocCLI
    }

    /// Returns the single pinned bundle signing identifier for `channel`.
    public static func expectedSigningIdentifier(for channel: AgentReleaseChannel) -> String {
      switch channel {
      case .stable:
        return stableSigningIdentifier
      case .preview:
        return previewSigningIdentifier
      }
    }

    /// Strict policy for Developer ID release builds pinned to a single channel bundle ID.
    public static func release(for channel: AgentReleaseChannel) -> Policy {
      Policy(
        expectedSigningIdentifier: expectedSigningIdentifier(for: channel),
        expectedTeamIdentifier: defaultTeamIdentifier,
        allowAdHocWithoutTeamIdentifier: false,
        allowStandaloneAdHocCLI: false)
    }

    /// Default self-anchored policy for `channel`.
    ///
    /// Trust is anchored on the CLI binary's own code signature (`SelfCodeIdentity`):
    /// - Developer-ID-signed CLI (or `SecCodeCopySelf` failure): zero ad-hoc fallback.
    /// - Ad-hoc bundled CLI (`<bundle>.app/Contents/MacOS/shaar`): matches either a full
    ///   Developer-ID server OR the exact sibling `<bundle>.app/Contents/MacOS/ArcusisBrowser`.
    /// - Standalone non-bundle ad-hoc CLI: permitted ONLY under `#if DEBUG`.
    public static func defaultForChannel(_ channel: AgentReleaseChannel) -> Policy {
      Policy(
        expectedSigningIdentifier: expectedSigningIdentifier(for: channel),
        expectedTeamIdentifier: defaultTeamIdentifier,
        allowAdHocWithoutTeamIdentifier: false,
        allowStandaloneAdHocCLI: defaultAllowStandaloneAdHocCLI)
    }
  }

  public let policy: Policy
  public let expectedEUID: uid_t
  public let expectedRUID: uid_t
  private let inspector: any CodeSignatureInspector
  private let selfSignatureProvider: any SelfCodeSignatureProvider

  public init(
    policy: Policy = .defaultForChannel(.stable),
    expectedEUID: uid_t = Darwin.geteuid(),
    expectedRUID: uid_t = Darwin.getuid(),
    inspector: any CodeSignatureInspector = SecurityFrameworkCodeSignatureInspector(),
    selfSignatureProvider: any SelfCodeSignatureProvider =
      SecurityFrameworkSelfCodeSignatureProvider()
  ) {
    self.policy = policy
    self.expectedEUID = expectedEUID
    self.expectedRUID = expectedRUID
    self.inspector = inspector
    self.selfSignatureProvider = selfSignatureProvider
  }

  /// Extracts `LOCAL_PEERTOKEN`, checks peer effective and real UID, and validates Shaar's signature.
  public func verifyConnectedServer(socketFD: Int32) throws -> audit_token_t {
    let auditToken = try Self.extractPeerAuditToken(socketFD: socketFD)
    let peerEUID = audit_token_to_euid(auditToken)
    guard peerEUID == expectedEUID else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server peer effective UID \(peerEUID) does not match current EUID \(expectedEUID).")
    }

    let peerRUID = audit_token_to_ruid(auditToken)
    guard peerRUID == expectedRUID else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server peer real UID \(peerRUID) does not match current RUID \(expectedRUID).")
    }

    let selfIdentity = selfSignatureProvider.currentSelfIdentity()
    let signature = try inspector.inspect(
      auditToken: auditToken, policy: policy, selfIdentity: selfIdentity)
    try Self.validate(signature: signature, against: policy, selfIdentity: selfIdentity)
    return auditToken
  }

  /// Pure validation of extracted peer signature attributes against a channel-pinned policy
  /// and the running CLI's own self-anchored code-signing identity.
  public static func validate(
    signature: VerifiedPeerCodeSignature,
    against policy: Policy,
    selfIdentity: SelfCodeIdentity = .failed
  ) throws {
    guard signature.isValid else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server process failed dynamic CS_VALID code-signature verification.")
    }

    guard !signature.isDebugged else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Refusing server process running with CS_DEBUGGED active.")
    }

    guard !signature.hasGetTaskAllowFlag else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Refusing server process carrying CS_GET_TASK_ALLOW.")
    }

    guard !signature.hasInvalidAllowedFlag else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Refusing server process carrying CS_INVALID_ALLOWED.")
    }

    if !signature.injectionEntitlements.isEmpty {
      let names = signature.injectionEntitlements.sorted().joined(separator: ", ")
      throw ShaarSocketClientError.serverVerificationFailed(
        "Refusing server process carrying injection entitlement(s): \(names).")
    }

    guard let signingID = signature.signingIdentifier, !signingID.isEmpty else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server process has no code signing identifier.")
    }

    // Ad-hoc bundled local harness CLI may authenticate its exact sibling bundle executable
    // when both carry the ad-hoc local verification identifiers (never allowed for Developer ID).
    let isAdHocVerificationSibling: Bool = {
      guard selfIdentity.isAdHocWithoutTeamIdentifier,
        signature.isAdHoc,
        (signature.teamIdentifier ?? "").isEmpty,
        selfIdentity.signingIdentifier == "\(Policy.verificationSigningIdentifier).cli",
        signingID == Policy.verificationSigningIdentifier,
        let expectedBundlePath = selfIdentity.expectedSiblingBundleExecutablePath,
        let peerPath = signature.executablePath
      else {
        return false
      }
      return peerPath == expectedBundlePath
    }()

    guard signingID == policy.expectedSigningIdentifier || isAdHocVerificationSibling else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Unexpected server signing identifier '\(signingID)' (expected '\(policy.expectedSigningIdentifier)')."
      )
    }

    // Check whether the peer satisfies Case A (strict Apple Developer ID release requirements).
    let satisfiesDeveloperIDRelease =
      !signature.isAdHoc
      && signature.hasHardenedRuntime
      && signature.hasLibraryValidation
      && signature.meetsAppleTrustAnchor
      && signature.teamIdentifier == policy.expectedTeamIdentifier

    if satisfiesDeveloperIDRelease {
      return
    }

    // Case B: CLI itself is validly ad-hoc signed with no Team ID.
    if selfIdentity.isAdHocWithoutTeamIdentifier {
      guard signature.isAdHoc, (signature.teamIdentifier ?? "").isEmpty else {
        throw ShaarSocketClientError.serverVerificationFailed(
          "Server process does not satisfy Apple Developer ID or ad-hoc verification policy.")
      }
      if isAdHocVerificationSibling {
        return
      }
      if let expectedSiblingPath = selfIdentity.expectedSiblingServerExecutablePath {
        guard let peerPath = signature.executablePath, peerPath == expectedSiblingPath else {
          throw ShaarSocketClientError.serverVerificationFailed(
            "Ad-hoc server executable path does not match sibling app bundle executable.")
        }
        return
      }
      // Standalone non-bundle ad-hoc CLI is allowed ONLY under `#if DEBUG` (allowStandaloneAdHocCLI).
      guard policy.allowStandaloneAdHocCLI || policy.allowAdHocWithoutTeamIdentifier else {
        throw ShaarSocketClientError.serverVerificationFailed(
          "Standalone non-bundle ad-hoc CLI cannot verify an ad-hoc server in release builds.")
      }
      return
    }

    // Explicit test/dev policy override (not used by production Developer ID builds).
    if policy.allowAdHocWithoutTeamIdentifier {
      guard signature.hasHardenedRuntime else {
        throw ShaarSocketClientError.serverVerificationFailed(
          "Server process is missing required CS_RUNTIME hardened runtime flag.")
      }
      if let teamID = signature.teamIdentifier, !teamID.isEmpty {
        guard teamID == policy.expectedTeamIdentifier else {
          throw ShaarSocketClientError.serverVerificationFailed(
            "Unexpected server Team Identifier '\(teamID)'.")
        }
      }
      return
    }

    // Case A failure: provide the most specific diagnostic reason.
    guard signature.hasHardenedRuntime else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server process is missing required CS_RUNTIME hardened runtime flag.")
    }
    guard signature.hasLibraryValidation else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server process is missing required library validation flag (CS_REQUIRE_LV / CS_FORCED_LV)."
      )
    }
    guard !signature.isAdHoc else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Ad-hoc signed server process is not permitted under release verification policy.")
    }
    guard signature.meetsAppleTrustAnchor else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server process did not satisfy Apple Developer ID trust requirement.")
    }
    guard let teamID = signature.teamIdentifier, !teamID.isEmpty else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Server process is missing required Team Identifier '\(policy.expectedTeamIdentifier)'.")
    }
    throw ShaarSocketClientError.serverVerificationFailed(
      "Unexpected server Team Identifier '\(teamID)'.")
  }

  /// Reads the kernel-populated `LOCAL_PEERTOKEN` (`audit_token_t`) from a connected Unix socket.
  public static func extractPeerAuditToken(socketFD: Int32) throws -> audit_token_t {
    var auditToken = audit_token_t()
    var tokenLength = socklen_t(MemoryLayout<audit_token_t>.size)
    let rc = withUnsafeMutablePointer(to: &auditToken) { pointer in
      Darwin.getsockopt(socketFD, SOL_LOCAL, LOCAL_PEERTOKEN, pointer, &tokenLength)
    }
    guard rc == 0 else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Failed to read LOCAL_PEERTOKEN from server socket (errno \(errno)).")
    }
    guard tokenLength == socklen_t(MemoryLayout<audit_token_t>.size) else {
      throw ShaarSocketClientError.serverVerificationFailed(
        "Unexpected LOCAL_PEERTOKEN length (\(tokenLength) bytes).")
    }
    return auditToken
  }
}
