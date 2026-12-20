// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import Darwin
  import Foundation
  import Security
  import ShaarAgentProtocol

  /// Stable local identity for an authenticated AI agent client peer within the window layer.
  /// Prefixed to avoid symbol collisions with `ShaarAgentProtocol` types.
  struct AgentWindowPeerKey: Hashable, Codable, Sendable {
    let rawValue: String

    init(_ rawValue: String) {
      self.rawValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  /// Composite registry key isolating every agent window to one (peer, profile) pair.
  struct AgentSessionBindingKey: Hashable, Sendable {
    let peerKey: AgentWindowPeerKey
    let profileID: UUID
  }

  /// Session permission level displayed in the persistent agent window banner.
  /// Raw values (`read`, `ask`, `full`) align directly with `ShaarAgentProtocol`.
  enum AgentWindowPermissionLevel: String, Codable, CaseIterable, Sendable {
    case read = "read"
    case ask = "ask"
    case full = "full"

    var localizedTitle: String {
      switch self {
      case .read: AgentBannerL10n.string("Read only")
      case .ask: AgentBannerL10n.string("Ask")
      case .full: AgentBannerL10n.string("Full")
      }
    }
  }

  /// Reason an ephemeral agent session was stopped and revoked.
  enum AgentStopReason: String, Codable, Equatable, Sendable {
    case userStopped = "user_stopped"
    case windowClosed = "window_closed"
    case closedByAgent = "closed_by_agent"
    case profileDeleted = "profile_deleted"
    case profileDisabled = "profile_disabled"
    case approvalRevoked = "approval_revoked"
    case hostDetached = "host_detached"
    case engineQuitting = "engine_quitting"
  }

  /// Structured error codes and deterministic CLI exit codes for agent window/page operations.
  enum AgentControlError: Error, LocalizedError, Equatable, Sendable {
    case invalidArgument(String)
    case sessionNotFound(String)
    case profileNotFound(UUID)
    case profileDeleting(UUID)
    case tabNotFound(UUID)
    case crossProfileAccessDenied(requestedProfileID: UUID?, boundProfileID: UUID)
    case privateWindowForbidden
    case urlBlocked(String)
    case sensitiveFieldRefused(String)
    case consentSheetActive
    case tabNotOwnedByAgent(UUID)
    case staleRef(String)
    case elementOccluded(String)
    case elementMutated(String)
    case screenshotMaskUnverified(String)
    case dangerousDownloadRefused(String)
    case timeout(String)
    case unsupportedEngineCapability(String)
    case windowUnavailable(String)
    case runtimeFailure(String)

    var exitCode: Int {
      switch self {
      case .invalidArgument: 2
      case .sessionNotFound, .profileNotFound, .tabNotFound: 3
      case .profileDeleting: 4
      case .crossProfileAccessDenied, .privateWindowForbidden, .urlBlocked, .tabNotOwnedByAgent: 5
      case .sensitiveFieldRefused, .screenshotMaskUnverified, .dangerousDownloadRefused: 6
      case .consentSheetActive: 7
      case .staleRef, .elementOccluded, .elementMutated: 8
      case .timeout: 9
      case .unsupportedEngineCapability: 10
      case .windowUnavailable, .runtimeFailure: 11
      }
    }

    var code: String {
      switch self {
      case .invalidArgument: "invalid_argument"
      case .sessionNotFound: "session_not_found"
      case .profileNotFound: "profile_not_found"
      case .profileDeleting: "profile_deleting"
      case .tabNotFound: "tab_not_found"
      case .crossProfileAccessDenied: "cross_profile_access_denied"
      case .privateWindowForbidden: "private_window_forbidden"
      case .urlBlocked: "url_blocked"
      case .sensitiveFieldRefused: "sensitive_field_refused"
      case .consentSheetActive: "consent_sheet_active"
      case .tabNotOwnedByAgent: "tab_not_owned_by_agent"
      case .staleRef: "stale_ref"
      case .elementOccluded: "element_occluded"
      case .elementMutated: "element_mutated"
      case .screenshotMaskUnverified: "screenshot_mask_unverified"
      case .dangerousDownloadRefused: "dangerous_download_refused"
      case .timeout: "timeout"
      case .unsupportedEngineCapability: "unsupported_engine_capability"
      case .windowUnavailable: "window_unavailable"
      case .runtimeFailure: "runtime_failure"
      }
    }

    var errorDescription: String? {
      switch self {
      case .invalidArgument(let detail): detail
      case .sessionNotFound(let detail): detail
      case .profileNotFound(let id): "Profile \(id.uuidString) was not found."
      case .profileDeleting(let id): "Profile \(id.uuidString) is currently being deleted."
      case .tabNotFound(let id): "Tab \(id.uuidString) is not available in this agent session."
      case .crossProfileAccessDenied(_, let bound):
        "Access denied: tab does not belong to bound profile \(bound.uuidString)."
      case .privateWindowForbidden: "Private windows are never accessible to agent control."
      case .urlBlocked(let detail): detail
      case .sensitiveFieldRefused(let detail): detail
      case .consentSheetActive:
        "Input is blocked while a browser consent or approval sheet is open."
      case .tabNotOwnedByAgent(let id):
        "Tab \(id.uuidString) is not owned by this agent session."
      case .staleRef(let detail): detail
      case .elementOccluded(let detail): detail
      case .elementMutated(let detail): detail
      case .screenshotMaskUnverified(let detail): detail
      case .dangerousDownloadRefused(let detail): detail
      case .timeout(let detail): detail
      case .unsupportedEngineCapability(let detail): detail
      case .windowUnavailable(let detail): detail
      case .runtimeFailure(let detail): detail
      }
    }
  }

  /// Strict URL policy for agent navigation, popups, and page inspection.
  /// Allows only HTTP and HTTPS origins while blocking internal, extension, local-file,
  /// executable schemes, extension stores, and credential vaults.
  enum AgentWindowURLPolicy {
    private static let blockedExactHosts: Set<String> = [
      "chromewebstore.google.com",
      "clients2.google.com",
      "clients2.googleusercontent.com",
      "update.googleapis.com",
      "addons.mozilla.org",
      "vault.bitwarden.com",
      "vault.bitwarden.eu",
      "passwords.google.com",
      "passwords.icloud.com",
      "dashlane.com",
      "vault.dashlane.com",
      "vault.proton.me",
      "pass.proton.me",
      "vault.keepersecurity.com",
      "keepersecurity.com",
      "1password.com",
      "1password.eu",
      "1password.ca",
      "my.1password.com",
      "lastpass.com",
      "vault.lastpass.com",
    ]

    private static let blockedHostSuffixes: [String] = [
      ".1password.com",
      ".1password.eu",
      ".1password.ca",
      ".lastpass.com",
      ".bitwarden.com",
      ".bitwarden.eu",
      ".keepersecurity.com",
      ".dashlane.com",
    ]

    static func validateOpenURL(_ raw: String) throws -> URL {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, trimmed.utf8.count <= 8_192,
        !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
      else {
        throw AgentControlError.urlBlocked(
          "URL is empty, too long, or contains control characters.")
      }
      // Enforce shared protocol URL policy first (blocks non-http(s), credentials, cloud metadata
      // 169.254.169.254 / fd00:ec2::254 / metadata.google.internal, link-local, unspecified IPs,
      // vault hosts, and normalized Web Store paths while preserving loopback 127.0.0.1:<port>).
      switch AgentURLPolicy.validateOpenURL(trimmed) {
      case .allow(let validated):
        return try validateExtraWindowRestrictions(validated)
      case .block(_, _, let message):
        throw AgentControlError.urlBlocked(message)
      }
    }

    static func validateOpenURL(_ url: URL) throws -> URL {
      try validateOpenURL(url.absoluteString)
    }

    private static func validateExtraWindowRestrictions(_ url: URL) throws -> URL {
      guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        let scheme = components.scheme?.lowercased(),
        scheme == "http" || scheme == "https"
      else {
        let scheme = url.scheme ?? "unknown"
        throw AgentControlError.urlBlocked(
          "Blocked URL scheme '\(scheme)': only http and https URLs are permitted.")
      }
      guard components.user == nil && components.password == nil else {
        throw AgentControlError.urlBlocked("URLs with embedded credentials are not permitted.")
      }
      guard let rawHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
        !rawHost.isEmpty
      else {
        throw AgentControlError.urlBlocked("URL must specify a valid host.")
      }
      let normalizedHost = normalizeHost(rawHost)
      let normalizedPath = normalizePath(components.percentEncodedPath)

      if blockedExactHosts.contains(normalizedHost)
        || blockedHostSuffixes.contains(where: { normalizedHost.hasSuffix($0) })
      {
        throw AgentControlError.urlBlocked(
          "Navigation to restricted host '\(normalizedHost)' is blocked.")
      }
      if normalizedHost == "chrome.google.com",
        pathHasPrefixSegment(normalizedPath, prefix: "/webstore")
      {
        throw AgentControlError.urlBlocked("Navigation to the Chrome Web Store is blocked.")
      }
      if normalizedHost == "microsoftedge.microsoft.com",
        pathHasPrefixSegment(normalizedPath, prefix: "/addons")
      {
        throw AgentControlError.urlBlocked("Navigation to extension stores is blocked.")
      }
      return url
    }

    /// Validates an engine-adopted popup URL (permits empty/`about:blank` or a valid HTTP/HTTPS URL).
    static func isAllowedPopupURL(_ raw: String) -> Bool {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty || trimmed.lowercased() == "about:blank" {
        return true
      }
      return (try? validateOpenURL(trimmed)) != nil
    }

    static func originString(for url: URL) -> String {
      guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        let scheme = components.scheme?.lowercased(),
        let host = components.host?.lowercased()
      else {
        return "null"
      }
      if let port = components.port {
        return "\(scheme)://\(host):\(port)"
      }
      return "\(scheme)://\(host)"
    }

    private static func normalizeHost(_ host: String) -> String {
      var result = host.lowercased()
      while result.hasSuffix(".") {
        result.removeLast()
      }
      if result.hasPrefix("[") && result.hasSuffix("]") {
        result = String(result.dropFirst().dropLast())
      }
      return result
    }

    private static func normalizePath(_ rawPercentEncodedPath: String) -> String {
      let decoded = rawPercentEncodedPath.removingPercentEncoding ?? rawPercentEncodedPath
      let lower = decoded.replacingOccurrences(of: "\\", with: "/").lowercased()
      var segments: [String] = []
      for part in lower.split(separator: "/", omittingEmptySubsequences: true) {
        if part == "." {
          continue
        } else if part == ".." {
          if !segments.isEmpty {
            segments.removeLast()
          }
        } else {
          segments.append(String(part))
        }
      }
      return "/" + segments.joined(separator: "/")
    }

    private static func pathHasPrefixSegment(_ normalizedPath: String, prefix: String) -> Bool {
      normalizedPath == prefix || normalizedPath.hasPrefix(prefix + "/")
    }
  }

  /// Wraps untrusted web page output in a 128-bit CSPRNG nonce-delimited envelope.
  enum AgentWindowUntrustedContent {
    struct Envelope: Codable, Equatable, Sendable {
      let nonce: String
      let origin: String
      let wrapped: String
    }

    static func makeNonce() -> String {
      var bytes = [UInt8](repeating: 0, count: 16)
      let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
      if status != errSecSuccess {
        var rng = SystemRandomNumberGenerator()
        for index in bytes.indices {
          bytes[index] = UInt8.random(in: 0...255, using: &rng)
        }
      }
      return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func wrap(_ content: String, origin: String, nonce: String = makeNonce()) -> Envelope {
      let cleanOrigin = sanitizeAttribute(origin)
      let safeNonce = sanitizeAttribute(nonce)
      let sanitizedBody = neutralizeDelimiter(content, nonce: safeNonce)
      let wrapped =
        """
        <shaar-untrusted-content nonce="\(safeNonce)" origin="\(cleanOrigin)">
        \(sanitizedBody)
        </shaar-untrusted-content nonce="\(safeNonce)">
        """
      return Envelope(nonce: safeNonce, origin: cleanOrigin, wrapped: wrapped)
    }

    private static func sanitizeAttribute(_ value: String) -> String {
      let stripped = value.replacingOccurrences(of: "\"", with: "")
        .replacingOccurrences(of: "<", with: "")
        .replacingOccurrences(of: ">", with: "")
        .replacingOccurrences(of: "\n", with: "")
        .replacingOccurrences(of: "\r", with: "")
      return String(stripped.prefix(256))
    }

    private static func neutralizeDelimiter(_ body: String, nonce: String) -> String {
      var result = body.replacingOccurrences(
        of: "</shaar-untrusted-content",
        with: "&lt;/shaar-untrusted-content",
        options: .caseInsensitive)
      result = result.replacingOccurrences(
        of: "<shaar-untrusted-content",
        with: "&lt;shaar-untrusted-content",
        options: .caseInsensitive)
      if !nonce.isEmpty {
        result = result.replacingOccurrences(
          of: nonce, with: "[redacted-nonce]", options: .caseInsensitive)
      }
      return result
    }
  }

  /// Validates filesystem paths for agent file uploads and download copy destinations.
  /// Normalizes paths (NFC + lowercase) for APFS case-insensitivity, rejects symlinks and
  /// disallowed symlink ancestors, validates via `O_NOFOLLOW`/`fstat`/`F_GETPATH`, and enforces
  /// the full sensitive-directory denylist against both `getpwuid(getuid())` and `HOME`.
  enum AgentFilePathPolicy {
    private static let sensitiveHomeSubpaths: [String] = [
      ".ssh",
      ".gnupg",
      ".aws",
      ".kube",
      ".docker",
      ".config",
      ".netrc",
      ".env",
      ".zshrc",
      ".zshenv",
      ".zprofile",
      ".zsh_history",
      ".bashrc",
      ".bash_profile",
      ".bash_history",
      ".profile",
      ".npmrc",
      ".gitconfig",
      ".git-credentials",
      "library/keychains",
      "library/cookies",
      "library/mail",
      "library/messages",
      "library/safari",
      "library/launchagents",
      "library/launchdaemons",
      "library/preferences",
      "library/application scripts",
      "library/containers",
      "library/group containers",
      "library/caches",
      "library/scriptingadditions",
      "library/services",
      "library/application support/arcusis browser",
      "library/application support/shaar engine preview",
      "library/application support/google/chrome",
      "library/application support/firefox",
      "library/application support/1password",
    ]

    private static let sensitiveAbsolutePrefixes: [String] = [
      "/etc",
      "/private/etc",
      "/system",
      "/library",
      "/applications",
      "/usr",
      "/bin",
      "/sbin",
      "/var/db",
      "/private/var/db",
      "/var/at",
      "/private/var/at",
      "/dev",
    ]

    /// Standard macOS root symlinks (`/tmp` -> `/private/tmp`, `/var` -> `/private/var`).
    private static let allowedSystemRootSymlinks: Set<String> = [
      "/tmp",
      "/var",
    ]

    static func validateUploadPaths(_ rawPaths: [String]) throws -> [String] {
      guard !rawPaths.isEmpty else {
        throw AgentControlError.invalidArgument("At least one file path is required for upload.")
      }
      var validated: [String] = []
      validated.reserveCapacity(rawPaths.count)
      for raw in rawPaths {
        let canonical = try validateSingleUploadPath(raw)
        validated.append(canonical)
      }
      return validated
    }

    static func validateSingleUploadPath(_ raw: String) throws -> String {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, !trimmed.contains("\0"), trimmed.hasPrefix("/") else {
        throw AgentControlError.invalidArgument(
          "Upload path must be a non-empty absolute path without NUL bytes.")
      }
      guard !hasDisallowedSymlinkAncestor(trimmed) else {
        throw AgentControlError.invalidArgument(
          "Symlinks and symlinked ancestors are not permitted for file upload.")
      }
      let fd = open(trimmed, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      guard fd >= 0 else {
        let err = errno
        if err == ELOOP {
          throw AgentControlError.invalidArgument("Symlinks are not permitted for file upload.")
        }
        throw AgentControlError.invalidArgument(
          "Upload target must be an existing readable regular file.")
      }
      defer { close(fd) }

      var st = stat()
      guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
        throw AgentControlError.invalidArgument(
          "Upload target must be an existing readable regular file.")
      }

      guard let kernelPath = canonicalPath(forFileDescriptor: fd) else {
        throw AgentControlError.invalidArgument(
          "Could not resolve canonical path for upload file.")
      }
      guard !isInSensitiveDirectory(path: kernelPath),
        !isInSensitiveDirectory(path: trimmed)
      else {
        throw AgentControlError.invalidArgument(
          "Upload path falls inside a restricted sensitive directory.")
      }
      return kernelPath
    }

    static func validateDownloadDestination(_ destinationURL: URL) throws -> URL {
      guard destinationURL.isFileURL else {
        throw AgentControlError.invalidArgument("Download destination must be a file URL.")
      }
      let rawPath = destinationURL.path
      guard !rawPath.isEmpty, !rawPath.contains("\0"), rawPath.hasPrefix("/") else {
        throw AgentControlError.invalidArgument("Download destination path is invalid.")
      }
      guard !rawPath.split(separator: "/").contains("..") else {
        throw AgentControlError.invalidArgument(
          "Download destination path must not contain '..' traversal segments.")
      }
      let filename = destinationURL.lastPathComponent
      guard !filename.isEmpty, filename != ".", filename != ".." else {
        throw AgentControlError.invalidArgument("Download destination filename is invalid.")
      }
      guard !isSymbolicLink(path: rawPath) else {
        throw AgentControlError.invalidArgument("Download destination must not be a symlink.")
      }
      let parentRaw = destinationURL.deletingLastPathComponent().path
      guard !hasDisallowedSymlinkAncestor(parentRaw) else {
        throw AgentControlError.invalidArgument(
          "Download destination parent directory must not traverse symlinks.")
      }
      let dirFD = open(parentRaw, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard dirFD >= 0 else {
        throw AgentControlError.invalidArgument(
          "Download destination parent directory does not exist or is a symlink.")
      }
      defer { close(dirFD) }

      guard let canonicalParent = canonicalPath(forFileDescriptor: dirFD) else {
        throw AgentControlError.invalidArgument(
          "Could not resolve canonical path for download destination parent.")
      }
      let canonicalDest = URL(filePath: canonicalParent)
        .appendingPathComponent(filename)
        .standardizedFileURL
      guard !isInSensitiveDirectory(path: canonicalDest.path),
        !isInSensitiveDirectory(path: canonicalParent),
        !isInSensitiveDirectory(path: rawPath)
      else {
        throw AgentControlError.invalidArgument(
          "Download destination falls inside a restricted sensitive directory.")
      }
      return canonicalDest
    }

    static func isInSensitiveDirectory(_ url: URL) -> Bool {
      isInSensitiveDirectory(path: url.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    static func isInSensitiveDirectory(path rawPath: String) -> Bool {
      let standardized = URL(filePath: rawPath).standardizedFileURL.path
      let resolved = URL(filePath: rawPath).resolvingSymlinksInPath().standardizedFileURL.path
      let candidates = [normalizeAPFS(standardized), normalizeAPFS(resolved)]

      for candidate in candidates {
        let components = candidate.split(separator: "/")
        if components.contains(".git") {
          return true
        }
        for prefix in sensitiveAbsolutePrefixes {
          if candidate == prefix || candidate.hasPrefix(prefix + "/") {
            return true
          }
        }
        for home in candidateHomeDirectories() {
          for relative in sensitiveHomeSubpaths {
            let full = home + "/" + relative
            if candidate == full || candidate.hasPrefix(full + "/") {
              return true
            }
          }
        }
      }
      return false
    }

    private static func normalizeAPFS(_ path: String) -> String {
      var normalized = path.precomposedStringWithCanonicalMapping.lowercased()
      while normalized.count > 1 && normalized.hasSuffix("/") {
        normalized.removeLast()
      }
      return normalized
    }

    private static func candidateHomeDirectories() -> [String] {
      var homes: [String] = []
      if let pw = getpwuid(getuid()), let dirPtr = pw.pointee.pw_dir {
        homes.append(String(cString: dirPtr))
      }
      if let envHome = ProcessInfo.processInfo.environment["HOME"], !envHome.isEmpty {
        homes.append(envHome)
      }
      homes.append(FileManager.default.homeDirectoryForCurrentUser.path)

      var unique: [String] = []
      var seen: Set<String> = []
      for raw in homes {
        for variant in [
          URL(filePath: raw).standardizedFileURL.path,
          URL(filePath: raw).resolvingSymlinksInPath().standardizedFileURL.path,
        ] {
          let norm = normalizeAPFS(variant)
          if !norm.isEmpty && seen.insert(norm).inserted {
            unique.append(norm)
          }
        }
      }
      return unique
    }

    private static func canonicalPath(forFileDescriptor fd: Int32) -> String? {
      var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
      guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
      let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
      return String(decoding: bytes, as: UTF8.self)
    }

    private static func hasDisallowedSymlinkAncestor(_ path: String) -> Bool {
      guard path.hasPrefix("/") else {
        return true
      }
      if path.split(separator: "/").contains("..") {
        return true
      }
      let standardized = URL(filePath: path).standardizedFileURL.path
      let parts = standardized.split(separator: "/").map(String.init)
      var current = ""
      for part in parts {
        current += "/" + part
        let normalized = normalizeAPFS(current)
        if allowedSystemRootSymlinks.contains(normalized) {
          continue
        }
        if isSymbolicLink(path: current) {
          return true
        }
      }
      return false
    }

    private static func isSymbolicLink(path: String) -> Bool {
      var st = stat()
      guard lstat(path, &st) == 0 else { return false }
      return (st.st_mode & S_IFMT) == S_IFLNK
    }
  }

  /// Engine ABI >= 28 capability constants for trusted input automation.
  /// Prefixed to avoid symbol collisions with `ShaarAgentProtocol.AgentEngineAutomationABI`.
  enum AgentWindowAutomationABI {
    static let minimumABIMinor: UInt32 = 28
    /// Matches `SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION` in engine ABI 1.28.
    static let automationCapabilityID: UInt32 = 4
  }

  /// Abstraction over engine-trusted automation (`SHAAR_DEVTOOLS_CAPABILITY_AUTOMATION`, ABI >= 28).
  /// On engines older than ABI minor 28 (`!supportsTrustedAutomation`), Phase 1 operations work
  /// via `developerCall`, guarded local-form HTML actions can use explicit `dom_fallback`, and
  /// trusted-only actions (`upload`, or when fallback is disallowed) return
  /// `AgentControlError.unsupportedEngineCapability`.
  @MainActor
  protocol AgentAutomationDriver: AnyObject {
    var supportsTrustedAutomation: Bool { get }

    func automationCall(
      _ method: String, params: [String: Any], tabID: String, profileID: String, windowID: String
    ) async throws -> [String: Any]
  }

  /// Default runtime driver backed by selector-based ObjC dispatch (`responds(to:)` + `method(for:)`).
  /// Works identically on `ARCShaarRuntime`, `ARCChromiumRuntime`, and mock `NSObject` subclasses
  /// without requiring Swift protocol conformance declarations.
  @MainActor
  final class RuntimeAgentAutomationDriver: AgentAutomationDriver {
    private static let supportedSelector = NSSelectorFromString("automationSupported")
    private static let callSelector = NSSelectorFromString(
      "automationCall:params:tabID:profileID:windowID:completion:")

    private typealias AutomationSupportedIMP = @convention(c) (AnyObject, Selector) -> ObjCBool
    private typealias AutomationCompletionBlock =
      @convention(block) (NSDictionary?, NSError?) -> Void
    private typealias AutomationCallIMP =
      @convention(c) (
        AnyObject, Selector, NSString, NSDictionary, NSString, NSString, NSString,
        AutomationCompletionBlock
      ) -> Void

    private weak var target: NSObject?

    init(runtime: ARCChromiumRuntime) {
      self.target = runtime
    }

    init(target: NSObject) {
      self.target = target
    }

    var supportsTrustedAutomation: Bool {
      guard let target,
        target.responds(to: Self.supportedSelector),
        target.responds(to: Self.callSelector),
        let imp = target.method(for: Self.supportedSelector)
      else {
        return false
      }
      let fn = unsafeBitCast(imp, to: AutomationSupportedIMP.self)
      return fn(target, Self.supportedSelector).boolValue
    }

    func automationCall(
      _ method: String, params: [String: Any], tabID: String, profileID: String, windowID: String
    ) async throws -> [String: Any] {
      guard let target, supportsTrustedAutomation,
        let imp = target.method(for: Self.callSelector)
      else {
        throw AgentControlError.unsupportedEngineCapability(
          "Trusted engine automation (\(method)) requires an engine with ABI >= 1.\(AgentWindowAutomationABI.minimumABIMinor)."
        )
      }
      let fn = unsafeBitCast(imp, to: AutomationCallIMP.self)
      let gate = CancellableContinuation<Data, any Error>()
      let encoded = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          gate.install(continuation)
          guard !Task.isCancelled else {
            gate.resume(throwing: CancellationError())
            return
          }
          let block: AutomationCompletionBlock = { result, error in
            if let error {
              gate.resume(throwing: error)
            } else if let result, JSONSerialization.isValidJSONObject(result),
              let data = try? JSONSerialization.data(withJSONObject: result)
            {
              gate.resume(returning: data)
            } else {
              gate.resume(
                throwing: AgentControlError.runtimeFailure(
                  "Trusted automation call '\(method)' returned no valid JSON result."))
            }
          }
          fn(
            target, Self.callSelector,
            method as NSString, params as NSDictionary,
            tabID as NSString, profileID as NSString, windowID as NSString,
            block)
        }
      } onCancel: {
        gate.resume(throwing: CancellationError())
      }
      guard
        let decoded = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any]
      else {
        throw AgentControlError.runtimeFailure(
          "Trusted automation call '\(method)' returned an unreadable reply.")
      }
      return decoded
    }
  }
#endif
