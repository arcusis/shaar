// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Dispatch
  import Foundation
  import Security
  import ShaarAgentProtocol
  import Synchronization

  /// Privacy-preserving builders and defense-in-depth wire sanitizers for discovery and profile
  /// selection RPC responses.
  public enum AgentControlPrivacyResponses {
    /// Identical anti-enumeration error message returned for both unknown and AI-disabled profiles.
    public static let profileUnavailableMessage =
      AgentProfileSelectionError.profileUnavailableWireError.message
    /// Identical anti-enumeration hint returned for both unknown and AI-disabled profiles.
    public static let profileUnavailableHint =
      AgentProfileSelectionError.profileUnavailableWireError.hint
      ?? "Enable AI Agent Control for the profile in Shaar Settings or run 'shaar profiles' to list available profiles."

    /// Strict allowlist of wire fields permitted in `status` responses. Every other field
    /// (including profile counts, enabled/disabled counts, active sessions, and window counts)
    /// is stripped before encoding.
    public static let allowedStatusKeys: Set<String> = [
      "status",
      "schemaVersion",
      "protocolVersion",
      "channel",
      "appVersion",
      "available",
      "supportsTrustedAutomation",
      "minimumTrustedAutomationABIMinor",
    ]

    /// Wire-safe anti-enumeration error returned identically for disabled and unknown profiles
    /// (`AgentProfileSelectionError.profileUnavailableWireError`, `details: nil`).
    public static func profileUnavailableFailureResponse(id: JSONRPCID) -> AgentRPCResponse {
      AgentRPCResponse(
        schemaVersion: AgentProtocolConstants.schemaVersion,
        id: id,
        ok: false,
        data: nil,
        untrusted: nil,
        error: AgentProfileSelectionError.profileUnavailableWireError
      )
    }

    /// Builds a `status` RPC response containing ONLY host availability and protocol metadata.
    /// Never includes total profile counts, disabled profile counts, profile names, or accounts.
    public static func statusResponse(
      id: JSONRPCID,
      channel: AgentReleaseChannel,
      appVersion: String? = nil
    ) -> AgentRPCResponse {
      var payload: [String: JSONValue] = [
        "status": .string("ok"),
        "schemaVersion": .int(Int64(AgentProtocolConstants.schemaVersion)),
        "protocolVersion": .int(Int64(AgentProtocolConstants.protocolVersion)),
        "channel": .string(channel.rawValue),
      ]
      if let appVersion, !appVersion.isEmpty {
        payload["appVersion"] = .string(appVersion)
      }
      return AgentRPCResponse.success(id: id, data: .object(payload))
    }

    /// Builds a privacy-preserving `profiles` (`profiles.list`) RPC response:
    /// - Omits private profiles and profiles without AI agent control enabled.
    /// - Accepts an optional `profileSelector` filter (used by pinned MCP servers) without
    ///   rejecting as `invalidRequest`.
    /// - Returns ONLY `id` and `name` for profiles the caller is NOT approved for.
    /// - Includes `accounts` (`provider`, `email`, optional `displayName`) ONLY for profiles this
    ///   caller is already approved for.
    public static func profilesListResponse(
      id: JSONRPCID,
      profiles: [AgentProfileCandidate],
      approvedProfileIDs: Set<UUID>,
      profileSelector: String? = nil
    ) -> AgentRPCResponse {
      let enabledRegular = profiles.filter { $0.agentEnabled && !$0.isPrivate }
      let selectedProfiles: [AgentProfileCandidate]
      let isScopedToSelector: Bool

      if let rawSelector = profileSelector,
        !rawSelector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        // Strip accounts from every profile this caller is not approved for BEFORE resolving so
        // email selectors can never act as an existence oracle for unapproved profiles.
        let sanitizedProfiles = profiles.map { profile in
          approvedProfileIDs.contains(profile.id)
            ? profile
            : AgentProfileCandidate(
              id: profile.id,
              name: profile.name,
              accounts: [],
              isPrivate: profile.isPrivate,
              agentEnabled: profile.agentEnabled
            )
        }
        let resolution = AgentProfileSelector.resolve(
          rawSelector,
          in: sanitizedProfiles,
          allowEmailMatching: !approvedProfileIDs.isEmpty
        )
        switch resolution {
        case .resolved(let matched):
          selectedProfiles = [matched]
          isScopedToSelector = true
        case .profileDisabled, .notFound, .ambiguous, .privateRefused, .invalidSelector,
          .emptySelector:
          if let failure = profileResolutionFailureResponse(id: id, resolution: resolution) {
            return failure
          }
          selectedProfiles = []
          isScopedToSelector = true
        }
      } else {
        selectedProfiles = enabledRegular
        isScopedToSelector = false
      }

      let encodedProfiles: [JSONValue] = selectedProfiles.map { profile in
        var entry: [String: JSONValue] = [
          "id": .string(profile.id.uuidString),
          "name": .string(profile.name),
        ]
        if approvedProfileIDs.contains(profile.id) {
          let encodedAccounts: [JSONValue] = profile.accounts.map { account in
            var accountObject: [String: JSONValue] = [
              "provider": .string(account.provider),
              "email": .string(account.email),
            ]
            if let displayName = account.displayName, !displayName.isEmpty {
              accountObject["displayName"] = .string(displayName)
            }
            return .object(accountObject)
          }
          entry["accounts"] = .array(encodedAccounts)
        }
        return .object(entry)
      }

      var responsePayload: [String: JSONValue] = ["profiles": .array(encodedProfiles)]
      if isScopedToSelector {
        responsePayload["scopedToSelector"] = .bool(true)
      }

      return AgentRPCResponse.success(
        id: id,
        data: .object(responsePayload)
      )
    }

    /// Maps any non-resolved `AgentProfileResolution` to a wire `AgentRPCResponse` failure.
    /// Disabled, private, and unknown profiles return the exact same `.profileNotFound` code,
    /// message, hint, and CLI exit code (`.notFound`).
    public static func profileResolutionFailureResponse(
      id: JSONRPCID,
      resolution: AgentProfileResolution
    ) -> AgentRPCResponse? {
      switch resolution {
      case .resolved:
        return nil
      case .profileDisabled, .privateRefused, .notFound:
        return profileUnavailableFailureResponse(id: id)
      case .ambiguous:
        return AgentRPCResponse.failure(
          id: id,
          code: .profileAmbiguous,
          message: "Profile selector matches multiple profiles.",
          hint: "Pass a specific profile UUID or exact profile name from 'shaar profiles'."
        )
      case .invalidSelector:
        return AgentRPCResponse.failure(
          id: id,
          code: .invalidArgument,
          message: "Invalid profile selector."
        )
      case .emptySelector:
        return AgentRPCResponse.failure(
          id: id,
          code: .profileRequired,
          message: "A profile selector is required for this command.",
          hint: "Pass --profile <name-or-id> or run 'shaar profiles'."
        )
      }
    }

    /// Defense-in-depth wire sanitizer applied to every outbound response before encoding:
    /// - Collapses both `.profileDisabled` and `.profileNotFound` identically to
    ///   `AgentProfileSelectionError.profileUnavailableWireError` (`details: nil`).
    /// - Filters `status` response payloads strictly through `allowedStatusKeys`.
    public static func sanitizeResponseForWire(
      _ response: AgentRPCResponse,
      method: AgentMethod
    ) -> AgentRPCResponse {
      if let error = response.error,
        error.code == .profileDisabled || error.code == .profileNotFound
      {
        return profileUnavailableFailureResponse(id: response.id)
      }

      if method == .status, case .object(let dict) = response.data {
        let filtered = dict.filter { allowedStatusKeys.contains($0.key) }
        if filtered.count != dict.count {
          return AgentRPCResponse(
            schemaVersion: response.schemaVersion,
            id: response.id,
            ok: response.ok,
            data: .object(filtered),
            untrusted: response.untrusted,
            error: response.error
          )
        }
      }

      return response
    }
  }

  /// Tuning and path configuration for `AgentControlSocketServer`.
  public struct AgentControlSocketConfiguration: Sendable {
    public static let maxSunPathBytes = AgentProtocolConstants.maxSunPathLength
    public static let defaultMaxConcurrentConnections =
      AgentProtocolConstants.maxConcurrentConnections
    public static let defaultMaxPreFirstRequestConnections =
      AgentProtocolConstants.maxUnauthenticatedConnections
    public static let defaultMaxUnverifiedBucketConnections =
      AgentProtocolConstants.maxUnauthenticatedConnections
    public static let defaultMaxInFlightRequestsPerConnection = 16
    /// 16 MiB outbound queue cap so legitimate 4–8 MiB screenshot responses never overflow
    /// while stalled slow readers are still dropped cleanly.
    public static let defaultMaxOutboundQueueBytes = 16 * 1024 * 1024
    public static let defaultHandshakeDeadline: TimeInterval =
      AgentProtocolConstants.handshakeTimeoutSeconds
    public static let defaultFrameReadDeadline: TimeInterval =
      AgentProtocolConstants.frameTimeoutSeconds
    public static let defaultWriteProgressDeadline: TimeInterval =
      AgentProtocolConstants.writeTimeoutSeconds
    public static let defaultUnverifiedIdleDeadline: TimeInterval = 30.0
    public static let defaultListenBacklog: Int32 = 16

    public let socketURL: URL
    public let endpointFileURL: URL?
    public let channel: AgentReleaseChannel
    public let maxConcurrentConnections: Int
    public let maxPreFirstRequestConnections: Int
    public let maxUnverifiedBucketConnections: Int
    public let maxInFlightRequestsPerConnection: Int
    public let maxFrameBytes: Int
    public let maxNestingDepth: Int
    public let maxOutboundQueueBytes: Int
    public let handshakeDeadline: TimeInterval
    public let frameReadDeadline: TimeInterval
    public let writeProgressDeadline: TimeInterval
    public let unverifiedIdleDeadline: TimeInterval
    public let listenBacklog: Int32

    public init(
      socketURL: URL,
      endpointFileURL: URL? = nil,
      channel: AgentReleaseChannel = .stable,
      maxConcurrentConnections: Int = defaultMaxConcurrentConnections,
      maxPreFirstRequestConnections: Int = defaultMaxPreFirstRequestConnections,
      maxUnverifiedBucketConnections: Int = defaultMaxUnverifiedBucketConnections,
      maxInFlightRequestsPerConnection: Int = defaultMaxInFlightRequestsPerConnection,
      maxFrameBytes: Int = AgentProtocolConstants.maxFrameBytes,
      maxNestingDepth: Int = AgentProtocolConstants.maxNestingDepth,
      maxOutboundQueueBytes: Int = defaultMaxOutboundQueueBytes,
      handshakeDeadline: TimeInterval = defaultHandshakeDeadline,
      frameReadDeadline: TimeInterval = defaultFrameReadDeadline,
      writeProgressDeadline: TimeInterval = defaultWriteProgressDeadline,
      unverifiedIdleDeadline: TimeInterval = defaultUnverifiedIdleDeadline,
      listenBacklog: Int32 = defaultListenBacklog
    ) {
      self.socketURL = socketURL
      self.endpointFileURL = endpointFileURL
      self.channel = channel
      self.maxConcurrentConnections = maxConcurrentConnections
      self.maxPreFirstRequestConnections = maxPreFirstRequestConnections
      self.maxUnverifiedBucketConnections = max(1, maxUnverifiedBucketConnections)
      self.maxInFlightRequestsPerConnection = max(1, maxInFlightRequestsPerConnection)
      self.maxFrameBytes = maxFrameBytes
      self.maxNestingDepth = maxNestingDepth
      self.maxOutboundQueueBytes = maxOutboundQueueBytes
      self.handshakeDeadline = handshakeDeadline
      self.frameReadDeadline = frameReadDeadline
      self.writeProgressDeadline = writeProgressDeadline
      self.unverifiedIdleDeadline = unverifiedIdleDeadline
      self.listenBacklog = listenBacklog
    }
  }

  /// Failure modes during hardened Unix socket server startup and publication.
  public enum AgentControlSocketServerError: Error, Equatable, Sendable {
    case alreadyStarted
    case invalidSocketFilename
    case socketPathTooLong(byteCount: Int, maxBytes: Int)
    case directoryCreationFailed(errno: Int32)
    case directorySymlinkOrNotDirectory(errno: Int32)
    case directoryOpenFailed(errno: Int32)
    case directoryNotDirectory
    case directoryOwnershipMismatch(expected: uid_t, actual: uid_t)
    case directoryPermissionFailed(errno: Int32)
    case directoryCanonicalPathFailed(errno: Int32)
    case directoryPathMismatch(expected: String, actual: String)
    case lockFileOpenFailed(errno: Int32)
    case lockFileInvalidMetadata
    case lockFileBusy
    case socketCreationFailed(errno: Int32)
    case socketBindFailed(errno: Int32)
    case socketPermissionFailed(errno: Int32)
    case socketListenFailed(errno: Int32)
    case socketMetadataInvalid
    case socketPublishFailed(errno: Int32)
    case endpointWriteFailed(errno: Int32)
  }

  /// Non-blocking macOS private `AF_UNIX` `SOCK_STREAM` IPC server with hardened directory
  /// publication, strict `LOCAL_PEERTOKEN` peer verification, incremental framing, and DoS limits.
  public final class AgentControlSocketServer: Sendable {
    public typealias RequestHandler =
      @Sendable (VerifiedAgentPeer, AgentRPCRequest) async -> AgentRPCResponse
    public typealias DisconnectHandler = @Sendable (VerifiedAgentPeer) -> Void

    private static let readBufferSize = 16 * 1024
    private static let maxAcceptsPerTurn = 16
    private static let maxFramesPerReadTurn = 16
    private static let maxBytesPerReadTurn = 256 * 1024
    private static let lockFilename = "ipc.lock"

    private let configuration: AgentControlSocketConfiguration
    private let peerVerifier: any PeerVerifierProtocol
    private let handler: RequestHandler
    private let onPeerDisconnected: DisconnectHandler?
    private let queue = DispatchQueue(
      label: "com.arcusis.browser.agent-control.socket", qos: .userInitiated)
    private let verificationQueue = DispatchQueue(
      label: "com.arcusis.browser.agent-control.verify",
      qos: .userInitiated,
      attributes: .concurrent
    )
    private let disconnectQueue = DispatchQueue(
      label: "com.arcusis.browser.agent-control.disconnect", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let state = Mutex(ServerState())

    public init(
      configuration: AgentControlSocketConfiguration,
      peerVerifier: (any PeerVerifierProtocol)? = nil,
      onPeerDisconnected: DisconnectHandler? = nil,
      handler: @escaping RequestHandler
    ) {
      self.configuration = configuration
      self.peerVerifier = peerVerifier ?? AgentPeerVerifier(channel: configuration.channel)
      self.onPeerDisconnected = onPeerDisconnected
      self.handler = handler
      queue.setSpecific(key: queueKey, value: 1)
    }

    deinit {
      stop()
    }

    /// Canonical filesystem path of the published Unix socket while the server is running.
    public var publishedSocketPath: String? {
      state.withLock { $0.publishedSocketPath }
    }

    /// Number of currently active verified client connections.
    public var activeConnectionCount: Int {
      state.withLock { $0.connections.count }
    }

    /// Hardens the socket directory, acquires `ipc.lock`, binds and atomically publishes the
    /// Unix socket, writes `endpoint.json` when configured, and starts accepting connections.
    public func start() throws {
      try runOnQueueSync {
        try startLockedOnQueue()
      }
    }

    /// Stops accepting connections, closes active clients, fires disconnect notifications,
    /// safely unlinks only the socket and endpoint belonging to this instance, and releases locks.
    public func stop() {
      runOnQueueSync {
        stopOnQueue()
      }
    }

    // MARK: - Startup & Publication

    private func startLockedOnQueue() throws {
      let alreadyRunning = state.withLock { $0.isRunning }
      guard !alreadyRunning else {
        throw AgentControlSocketServerError.alreadyStarted
      }

      let rawPath = configuration.socketURL.path
      if rawPath.split(separator: "/").contains("..") {
        throw AgentControlSocketServerError.directorySymlinkOrNotDirectory(errno: ELOOP)
      }
      let rawByteCount = rawPath.utf8.count
      guard rawByteCount <= AgentControlSocketConfiguration.maxSunPathBytes else {
        throw AgentControlSocketServerError.socketPathTooLong(
          byteCount: rawByteCount,
          maxBytes: AgentControlSocketConfiguration.maxSunPathBytes
        )
      }

      let finalName = configuration.socketURL.lastPathComponent
      guard !finalName.isEmpty, finalName != ".", finalName != "..", !finalName.contains("/")
      else {
        throw AgentControlSocketServerError.invalidSocketFilename
      }

      let socketDirURL = configuration.socketURL.deletingLastPathComponent()
      let (dirFD, canonicalDirPath) = try Self.openHardenedDirectory(at: socketDirURL)
      var keepDirFD = false
      defer {
        if !keepDirFD {
          Darwin.close(dirFD)
        }
      }

      let publishedPath = "\(canonicalDirPath)/\(finalName)"
      let publishedBytes = publishedPath.utf8.count
      guard publishedBytes <= AgentControlSocketConfiguration.maxSunPathBytes else {
        throw AgentControlSocketServerError.socketPathTooLong(
          byteCount: publishedBytes,
          maxBytes: AgentControlSocketConfiguration.maxSunPathBytes
        )
      }

      let lockFD = try Self.acquireLockFile(in: dirFD)
      var keepLockFD = false
      defer {
        if !keepLockFD {
          Darwin.close(lockFD)
        }
      }

      let (listenFD, ownDev, ownIno) = try Self.bindAndPublishSocket(
        in: dirFD,
        canonicalDirPath: canonicalDirPath,
        finalName: finalName,
        backlog: configuration.listenBacklog
      )
      var keepListenFD = false
      var unlinkPublishedOnFailure = true
      defer {
        if unlinkPublishedOnFailure {
          Self.safeUnlinkSocket(
            in: dirFD, name: finalName, expectedDev: ownDev, expectedIno: ownIno)
        }
        if !keepListenFD {
          Darwin.close(listenFD)
        }
      }

      // Write endpoint.json strictly while holding ipc.lock (lockFD).
      let currentPID = getpid()
      var endpointDev: dev_t = 0
      var endpointIno: ino_t = 0
      if let endpointFileURL = configuration.endpointFileURL {
        let endpointIdentity = try Self.writeEndpointFile(
          at: endpointFileURL,
          socketPath: publishedPath,
          pid: currentPID,
          channel: configuration.channel
        )
        endpointDev = endpointIdentity.dev
        endpointIno = endpointIdentity.ino
      }

      let acceptSource = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
      acceptSource.setEventHandler { [weak self] in
        self?.acceptPendingConnections()
      }
      acceptSource.setCancelHandler {
        Darwin.close(listenFD)
      }

      state.withLock { server in
        server.isRunning = true
        server.runGeneration &+= 1
        server.pendingVerifications = 0
        server.dirFD = dirFD
        server.lockFD = lockFD
        server.listenFD = listenFD
        server.finalSocketName = finalName
        server.ownDev = ownDev
        server.ownIno = ownIno
        server.publishedSocketPath = publishedPath
        server.endpointFileURL = configuration.endpointFileURL
        server.endpointDev = endpointDev
        server.endpointIno = endpointIno
        server.ownerPID = currentPID
        server.acceptSource = acceptSource
      }

      keepDirFD = true
      keepLockFD = true
      keepListenFD = true
      unlinkPublishedOnFailure = false

      acceptSource.resume()
    }

    private func stopOnQueue() {
      let snapshot:
        (
          wasRunning: Bool,
          acceptSource: (any DispatchSourceRead)?,
          dirFD: Int32,
          lockFD: Int32,
          finalSocketName: String?,
          ownDev: dev_t,
          ownIno: ino_t,
          endpointFileURL: URL?,
          endpointDev: dev_t,
          endpointIno: ino_t,
          publishedSocketPath: String?,
          ownerPID: pid_t,
          connectionIDs: [UUID]
        ) = state.withLock { server in
          let result = (
            server.isRunning,
            server.acceptSource,
            server.dirFD,
            server.lockFD,
            server.finalSocketName,
            server.ownDev,
            server.ownIno,
            server.endpointFileURL,
            server.endpointDev,
            server.endpointIno,
            server.publishedSocketPath,
            server.ownerPID,
            Array(server.connections.keys)
          )
          server.isRunning = false
          server.pendingVerifications = 0
          server.acceptSource = nil
          server.dirFD = -1
          server.lockFD = -1
          server.listenFD = -1
          server.finalSocketName = nil
          server.ownDev = 0
          server.ownIno = 0
          server.publishedSocketPath = nil
          server.endpointFileURL = nil
          server.endpointDev = 0
          server.endpointIno = 0
          server.ownerPID = 0
          return result
        }

      guard snapshot.wasRunning else { return }

      snapshot.acceptSource?.cancel()

      for connectionID in snapshot.connectionIDs {
        closeConnectionOnQueue(id: connectionID)
      }

      // Unlink socket and endpoint.json strictly while still holding ipc.lock (lockFD).
      if snapshot.dirFD >= 0, let name = snapshot.finalSocketName {
        Self.safeUnlinkSocket(
          in: snapshot.dirFD,
          name: name,
          expectedDev: snapshot.ownDev,
          expectedIno: snapshot.ownIno
        )
      }

      if let endpointFileURL = snapshot.endpointFileURL,
        let publishedPath = snapshot.publishedSocketPath
      {
        Self.safeUnlinkEndpointFile(
          at: endpointFileURL,
          expectedPID: snapshot.ownerPID,
          expectedSocketPath: publishedPath,
          expectedDev: snapshot.endpointDev,
          expectedIno: snapshot.endpointIno
        )
      }

      // Release ipc.lock only after socket and endpoint cleanup finish.
      if snapshot.lockFD >= 0 {
        Darwin.close(snapshot.lockFD)
      }
      if snapshot.dirFD >= 0 {
        Darwin.close(snapshot.dirFD)
      }
    }

    // MARK: - Accept & Connection Lifecycle

    private func acceptPendingConnections() {
      let listenFD = state.withLock { $0.isRunning ? $0.listenFD : -1 }
      guard listenFD >= 0 else { return }

      var acceptedThisTurn = 0
      while acceptedThisTurn < Self.maxAcceptsPerTurn {
        let clientFD = Darwin.accept(listenFD, nil, nil)
        if clientFD < 0 {
          if errno == EINTR { continue }
          break
        }
        acceptedThisTurn += 1

        guard Self.configureNonBlockingDescriptor(clientFD) else {
          Darwin.close(clientFD)
          continue
        }

        // Count in-flight peer verifications against both total and pre-first-request caps.
        let reservedGeneration: UInt64? = state.withLock { server in
          guard server.isRunning else { return nil }
          let totalSlots = server.connections.count + server.pendingVerifications
          guard totalSlots < configuration.maxConcurrentConnections else {
            return nil
          }
          let preFirstCount =
            server.pendingVerifications
            + server.connections.values.reduce(0) { count, conn in
              count + (conn.hasCompletedFirstRequest ? 0 : 1)
            }
          guard preFirstCount < configuration.maxPreFirstRequestConnections else {
            return nil
          }
          server.pendingVerifications += 1
          return server.runGeneration
        }
        guard let runGeneration = reservedGeneration else {
          Darwin.close(clientFD)
          continue
        }

        // Offload Security.framework peer verification off the accept/IO queue so slow or
        // adversarial accepts cannot stall active connections. Concurrency is strictly bounded
        // by `maxPreFirstRequestConnections`.
        let verifier = peerVerifier
        verificationQueue.async { [weak self] in
          let result = Result { try verifier.verify(fileDescriptor: clientFD) }
          guard let self else {
            Darwin.close(clientFD)
            return
          }
          self.queue.async {
            self.completePeerVerificationOnQueue(
              fileDescriptor: clientFD,
              runGeneration: runGeneration,
              result: result
            )
          }
        }
      }
    }

    private func completePeerVerificationOnQueue(
      fileDescriptor: Int32,
      runGeneration: UInt64,
      result: Result<VerifiedAgentPeer, any Error>
    ) {
      let shouldRegister = state.withLock { server -> Bool in
        guard server.runGeneration == runGeneration else {
          return false
        }
        server.pendingVerifications = max(0, server.pendingVerifications - 1)
        return server.isRunning
      }
      guard shouldRegister else {
        Darwin.close(fileDescriptor)
        return
      }

      switch result {
      case .success(let peer):
        registerConnectionOnQueue(fileDescriptor: fileDescriptor, peer: peer)
      case .failure:
        Darwin.close(fileDescriptor)
      }
    }

    private func registerConnectionOnQueue(fileDescriptor: Int32, peer: VerifiedAgentPeer) {
      // Check running state and per-unverified-bucket slot cap BEFORE creating any DispatchSource
      // so we never drop a suspended source or leak `fileDescriptor`.
      let canAccept = state.withLock { server -> Bool in
        guard server.isRunning else { return false }
        if peer.rateLimitBucket == .localUnverifiedBucket {
          let unverifiedCount = server.connections.values.reduce(0) { count, conn in
            count + (conn.peer.rateLimitBucket == .localUnverifiedBucket ? 1 : 0)
          }
          guard unverifiedCount < configuration.maxUnverifiedBucketConnections else {
            return false
          }
        }
        return true
      }
      guard canAccept else {
        Darwin.close(fileDescriptor)
        return
      }

      let connectionID = UUID()
      // Initial count = 2: 1 for the live connection pin + 1 for `readSource`.
      let descriptorCloser = DescriptorCloser(fd: fileDescriptor, initialSources: 2)
      let readSource = DispatchSource.makeReadSource(fileDescriptor: fileDescriptor, queue: queue)
      readSource.setEventHandler { [weak self] in
        self?.handleReadable(connectionID: connectionID)
      }
      // Capture `descriptorCloser` STRONGLY so `close(fd)` always runs even if `self` deallocates.
      readSource.setCancelHandler {
        descriptorCloser.sourceDidCancel()
      }

      let handshakeTimer = makeOneShotTimer(deadline: configuration.handshakeDeadline) {
        [weak self] in
        self?.handleHandshakeTimeout(connectionID: connectionID)
      }

      // Peer verification has already completed via `LOCAL_PEERTOKEN` before byte 0, so verified
      // single-shot connections (such as `shaar fill --value-stdin` up to 1 MiB) keep the full
      // configured `maxFrameBytes` (default 8 MiB) starting from the first frame.
      let connection = ConnectionState(
        id: connectionID,
        fd: fileDescriptor,
        descriptorCloser: descriptorCloser,
        peer: peer,
        frameReader: AgentFrameReader(
          maxFrameBytes: configuration.maxFrameBytes,
          maxNestingDepth: configuration.maxNestingDepth
        ),
        readSource: readSource,
        handshakeTimer: handshakeTimer
      )

      let inserted = state.withLock { server -> Bool in
        guard server.isRunning else { return false }
        if peer.rateLimitBucket == .localUnverifiedBucket {
          let unverifiedCount = server.connections.values.reduce(0) { count, conn in
            count + (conn.peer.rateLimitBucket == .localUnverifiedBucket ? 1 : 0)
          }
          guard unverifiedCount < configuration.maxUnverifiedBucketConnections else {
            return false
          }
        }
        server.connections[connectionID] = connection
        return true
      }
      guard inserted else {
        // Release the connection pin and cancel+resume both sources so libdispatch never crashes
        // on a suspended object and `descriptorCloser` closes `fileDescriptor`.
        descriptorCloser.sourceDidCancel()
        Self.cancelUnresumed(handshakeTimer)
        Self.cancelUnresumed(readSource)
        return
      }

      readSource.resume()
      handshakeTimer.resume()
    }

    private func handleReadable(connectionID: UUID) {
      var readBuffer = [UInt8](repeating: 0, count: Self.readBufferSize)
      var bytesReadThisTurn = 0
      var framesDispatchedThisTurn = 0

      while bytesReadThisTurn < Self.maxBytesPerReadTurn
        && framesDispatchedThisTurn < Self.maxFramesPerReadTurn
      {
        let fd = state.withLock { server -> Int32 in
          guard let conn = server.connections[connectionID],
            !conn.isClosing,
            !conn.peerDidHalfClose
          else {
            return -1
          }
          return conn.fd
        }
        guard fd >= 0 else { return }

        // Use recvmsg(2) so any peer-injected SCM_RIGHTS ancillary file descriptors are
        // detected, immediately closed (preventing FD-exhaustion attacks), and the connection
        // dropped before processing any payload bytes.
        let recvOutcome = Self.receiveRejectingAncillaryData(from: fd, into: &readBuffer)
        switch recvOutcome {
        case .eof:
          handlePeerHalfCloseOnQueue(connectionID: connectionID)
          return
        case .wouldBlock:
          return
        case .ancillaryDataRejected, .error:
          closeConnectionOnQueue(id: connectionID)
          return
        case .bytes(let bytesRead):
          bytesReadThisTurn += bytesRead
          let chunk = Data(readBuffer[..<bytesRead])
          enum FeedOutcome {
            case missing
            case frames([Data], VerifiedAgentPeer, Bool)
            case failed
          }

          let outcome: FeedOutcome = state.withLock { server in
            guard var conn = server.connections[connectionID], !conn.isClosing else {
              return .missing
            }
            do {
              let frames = try conn.frameReader.append(chunk)
              let hasPartialTail = conn.frameReader.bufferedByteCount > 0
              server.connections[connectionID] = conn
              return .frames(frames, conn.peer, hasPartialTail)
            } catch {
              return .failed
            }
          }

          switch outcome {
          case .missing:
            return
          case .failed:
            closeConnectionOnQueue(id: connectionID)
            return
          case .frames(let frames, let peer, let hasPartialTail):
            updateReadFrameTimerOnQueue(
              connectionID: connectionID,
              completedFrame: !frames.isEmpty,
              hasPartialTail: hasPartialTail
            )

            for frame in frames {
              framesDispatchedThisTurn += 1
              guard validateJSONNestingDepth(frame, maxDepth: configuration.maxNestingDepth) else {
                closeConnectionOnQueue(id: connectionID)
                return
              }

              // Peek `schemaVersion` + `id` before strict `AgentRPCRequest` decode so newer
              // protocol versions (which may add top-level keys or methods) still receive a
              // structured `.protocolMismatch` error instead of a silent disconnect.
              if let probe = try? JSONDecoder().decode(SchemaVersionProbe.self, from: frame),
                let version = probe.schemaVersion,
                version != AgentProtocolConstants.schemaVersion
              {
                markFirstRequestCompletedOnQueue(connectionID: connectionID)
                let mismatch = AgentRPCResponse.failure(
                  id: probe.id ?? .string("unknown"),
                  code: .protocolMismatch,
                  message:
                    "Unsupported protocol schemaVersion \(version); expected \(AgentProtocolConstants.schemaVersion).",
                  hint: "Update the Shaar CLI to match the running Shaar browser version."
                )
                enqueueDirectResponseOnQueue(
                  mismatch, method: .status, connectionID: connectionID)
                continue
              }

              let request: AgentRPCRequest
              do {
                request = try JSONDecoder().decode(AgentRPCRequest.self, from: frame)
              } catch {
                closeConnectionOnQueue(id: connectionID)
                return
              }

              markFirstRequestCompletedOnQueue(connectionID: connectionID)

              // Validate protocol schemaVersion and return a structured `.protocolMismatch`
              // response rather than dropping the connection silently.
              guard request.schemaVersion == AgentProtocolConstants.schemaVersion else {
                let mismatch = AgentRPCResponse.failure(
                  id: request.id,
                  code: .protocolMismatch,
                  message:
                    "Unsupported protocol schemaVersion \(request.schemaVersion); expected \(AgentProtocolConstants.schemaVersion).",
                  hint: "Update the Shaar CLI to match the running Shaar browser version."
                )
                enqueueDirectResponseOnQueue(
                  mismatch, method: request.method, connectionID: connectionID)
                continue
              }

              let peerWithHint = peer.withReportedHint(request.clientHint)
              dispatchRequestOnQueue(
                connectionID: connectionID, peer: peerWithHint, request: request)
            }
          }
        }
      }
    }

    private func handlePeerHalfCloseOnQueue(connectionID: UUID) {
      enum HalfCloseAction {
        case none
        case closeImmediately
        case drain(
          readSource: (any DispatchSourceRead)?,
          handshakeTimer: (any DispatchSourceTimer)?,
          readFrameTimer: (any DispatchSourceTimer)?,
          idleTimer: (any DispatchSourceTimer)?
        )
      }

      let action: HalfCloseAction = state.withLock { server in
        guard var conn = server.connections[connectionID], !conn.isClosing else { return .none }
        // Truncated incomplete frame on EOF is a framing error -> close immediately.
        if conn.frameReader.bufferedByteCount > 0 {
          return .closeImmediately
        }
        // If no in-flight requests and no buffered outbound bytes remain, close immediately.
        if conn.inFlightTasks.isEmpty && conn.outboundBufferedBytes == 0 {
          return .closeImmediately
        }
        // Distinguish full peer close/kill (`EPIPE` on 0-byte send) from graceful `SHUT_WR`
        // half-close: if the peer's read side is already closed, close immediately so all
        // in-flight tasks cancel and `onPeerDisconnected` fires without waiting for handlers.
        if Self.isPeerWriteSideClosed(conn.fd) {
          return .closeImmediately
        }
        // Peer performed a genuine `SHUT_WR` half-close: keep the write side alive until
        // in-flight handlers and outbound chunks drain, while monitoring for subsequent close.
        conn.peerDidHalfClose = true
        let readSource = conn.readSource
        let handshakeTimer = conn.handshakeTimer
        let readFrameTimer = conn.readFrameTimer
        let idleTimer = conn.idleTimer
        conn.readSource = nil
        conn.handshakeTimer = nil
        conn.readFrameTimer = nil
        conn.idleTimer = nil
        server.connections[connectionID] = conn
        return .drain(
          readSource: readSource,
          handshakeTimer: handshakeTimer,
          readFrameTimer: readFrameTimer,
          idleTimer: idleTimer
        )
      }

      switch action {
      case .none:
        return
      case .closeImmediately:
        closeConnectionOnQueue(id: connectionID)
      case .drain(let readSource, let handshakeTimer, let readFrameTimer, let idleTimer):
        handshakeTimer?.cancel()
        readFrameTimer?.cancel()
        idleTimer?.cancel()
        readSource?.cancel()
        startHalfCloseDisconnectMonitorOnQueue(connectionID: connectionID)
      }
    }

    private func startHalfCloseDisconnectMonitorOnQueue(connectionID: UUID) {
      let shouldArm = state.withLock { server -> Bool in
        guard let conn = server.connections[connectionID], !conn.isClosing, conn.peerDidHalfClose,
          conn.halfCloseMonitorTimer == nil
        else {
          return false
        }
        return true
      }
      guard shouldArm else { return }

      let monitor = DispatchSource.makeTimerSource(queue: queue)
      monitor.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50))
      monitor.setEventHandler { [weak self] in
        self?.pollHalfClosedPeerOnQueue(connectionID: connectionID)
      }

      let attached = state.withLock { server -> Bool in
        guard var conn = server.connections[connectionID], !conn.isClosing, conn.peerDidHalfClose,
          conn.halfCloseMonitorTimer == nil
        else {
          return false
        }
        conn.halfCloseMonitorTimer = monitor
        server.connections[connectionID] = conn
        return true
      }
      if attached {
        monitor.resume()
      } else {
        Self.cancelUnresumed(monitor)
      }
    }

    private func pollHalfClosedPeerOnQueue(connectionID: UUID) {
      let fdToCheck = state.withLock { server -> Int32 in
        guard let conn = server.connections[connectionID], !conn.isClosing, conn.peerDidHalfClose
        else {
          return -1
        }
        return conn.fd
      }
      guard fdToCheck >= 0 else { return }
      if Self.isPeerWriteSideClosed(fdToCheck) {
        closeConnectionOnQueue(id: connectionID)
      }
    }

    private func armUnverifiedIdleTimerOnQueue(connectionID: UUID) {
      let shouldArm = state.withLock { server -> Bool in
        guard let conn = server.connections[connectionID],
          !conn.isClosing,
          !conn.peerDidHalfClose,
          conn.peer.rateLimitBucket == .localUnverifiedBucket,
          conn.inFlightTasks.isEmpty,
          conn.outboundBufferedBytes == 0
        else {
          return false
        }
        return true
      }
      guard shouldArm else { return }

      let newTimer = makeOneShotTimer(deadline: configuration.unverifiedIdleDeadline) {
        [weak self] in
        self?.handleUnverifiedIdleTimeout(connectionID: connectionID)
      }

      let outcome: (attached: Bool, previous: (any DispatchSourceTimer)?) = state.withLock {
        server in
        guard var conn = server.connections[connectionID],
          !conn.isClosing,
          !conn.peerDidHalfClose,
          conn.peer.rateLimitBucket == .localUnverifiedBucket,
          conn.inFlightTasks.isEmpty,
          conn.outboundBufferedBytes == 0
        else {
          return (false, nil)
        }
        let old = conn.idleTimer
        conn.idleTimer = newTimer
        server.connections[connectionID] = conn
        return (true, old)
      }

      if !outcome.attached {
        Self.cancelUnresumed(newTimer)
        return
      }
      outcome.previous?.cancel()
      newTimer.resume()
    }

    private func cancelIdleTimerOnQueue(connectionID: UUID) {
      let oldTimer: (any DispatchSourceTimer)? = state.withLock { server in
        guard var conn = server.connections[connectionID] else { return nil }
        let timer = conn.idleTimer
        conn.idleTimer = nil
        server.connections[connectionID] = conn
        return timer
      }
      oldTimer?.cancel()
    }

    private func handleUnverifiedIdleTimeout(connectionID: UUID) {
      let shouldClose = state.withLock { server -> Bool in
        guard let conn = server.connections[connectionID], !conn.isClosing else { return false }
        return conn.peer.rateLimitBucket == .localUnverifiedBucket
          && conn.inFlightTasks.isEmpty
          && conn.outboundBufferedBytes == 0
      }
      if shouldClose {
        closeConnectionOnQueue(id: connectionID)
      }
    }

    private func markFirstRequestCompletedOnQueue(connectionID: UUID) {
      let timerToCancel: (any DispatchSourceTimer)? = state.withLock { server in
        guard var conn = server.connections[connectionID], !conn.hasCompletedFirstRequest else {
          return nil
        }
        conn.hasCompletedFirstRequest = true
        let timer = conn.handshakeTimer
        conn.handshakeTimer = nil
        server.connections[connectionID] = conn
        return timer
      }
      timerToCancel?.cancel()
    }

    private func updateReadFrameTimerOnQueue(
      connectionID: UUID,
      completedFrame: Bool,
      hasPartialTail: Bool
    ) {
      if completedFrame || !hasPartialTail {
        let timerToCancel: (any DispatchSourceTimer)? = state.withLock { server in
          guard var conn = server.connections[connectionID] else { return nil }
          let timer = conn.readFrameTimer
          conn.readFrameTimer = nil
          server.connections[connectionID] = conn
          return timer
        }
        timerToCancel?.cancel()
      }

      if hasPartialTail {
        let needsTimer = state.withLock { server -> Bool in
          guard let conn = server.connections[connectionID], !conn.isClosing else { return false }
          return conn.readFrameTimer == nil
        }
        guard needsTimer else { return }

        let timer = makeOneShotTimer(deadline: configuration.frameReadDeadline) { [weak self] in
          self?.closeConnectionOnQueue(id: connectionID)
        }
        let attached = state.withLock { server -> Bool in
          guard var conn = server.connections[connectionID], !conn.isClosing,
            conn.readFrameTimer == nil
          else {
            return false
          }
          conn.readFrameTimer = timer
          server.connections[connectionID] = conn
          return true
        }
        if attached {
          timer.resume()
        } else {
          Self.cancelUnresumed(timer)
        }
      }
    }

    private func handleHandshakeTimeout(connectionID: UUID) {
      let shouldClose = state.withLock { server -> Bool in
        guard let conn = server.connections[connectionID] else { return false }
        return !conn.hasCompletedFirstRequest
      }
      if shouldClose {
        closeConnectionOnQueue(id: connectionID)
      }
    }

    private func dispatchRequestOnQueue(
      connectionID: UUID,
      peer: VerifiedAgentPeer,
      request: AgentRPCRequest
    ) {
      let canSpawn = state.withLock { server -> Bool? in
        guard let conn = server.connections[connectionID], !conn.isClosing else { return nil }
        return conn.inFlightTasks.count < configuration.maxInFlightRequestsPerConnection
      }
      guard let allowed = canSpawn else { return }
      guard allowed else {
        let busyResponse = AgentRPCResponse.failure(
          id: request.id,
          code: .busy,
          message: "Too many concurrent in-flight requests on this connection.",
          hint: "Wait for an active request to finish before sending another."
        )
        enqueueDirectResponseOnQueue(
          busyResponse, method: request.method, connectionID: connectionID)
        return
      }

      let taskID = UUID()
      cancelIdleTimerOnQueue(connectionID: connectionID)
      let requestHandler = handler
      let method = request.method
      let task = Task<Void, Never> { [weak self] in
        let response = await requestHandler(peer, request)
        guard !Task.isCancelled, let self else { return }
        self.queue.async {
          self.sendResponseOnQueue(
            response, method: method, connectionID: connectionID, taskID: taskID)
        }
      }

      let stored = state.withLock { server -> Bool in
        guard var conn = server.connections[connectionID], !conn.isClosing else { return false }
        conn.inFlightTasks[taskID] = task
        server.connections[connectionID] = conn
        return true
      }
      if !stored {
        task.cancel()
      }
    }

    private func sendResponseOnQueue(
      _ response: AgentRPCResponse,
      method: AgentMethod,
      connectionID: UUID,
      taskID: UUID
    ) {
      let stillOpen = state.withLock { server -> Bool in
        guard var conn = server.connections[connectionID], !conn.isClosing else { return false }
        conn.inFlightTasks.removeValue(forKey: taskID)
        server.connections[connectionID] = conn
        return true
      }
      guard stillOpen else { return }

      enqueueDirectResponseOnQueue(response, method: method, connectionID: connectionID)
    }

    private func enqueueDirectResponseOnQueue(
      _ response: AgentRPCResponse,
      method: AgentMethod,
      connectionID: UUID
    ) {
      let sanitizedResponse = AgentControlPrivacyResponses.sanitizeResponseForWire(
        response, method: method)

      let framed: Data
      do {
        let encoded = try JSONEncoder().encode(sanitizedResponse)
        framed = try AgentIPCFrame.encode(
          encoded,
          maxBytes: configuration.maxFrameBytes,
          maxNestingDepth: configuration.maxNestingDepth
        )
      } catch {
        closeConnectionOnQueue(id: connectionID)
        return
      }

      let enqueued = state.withLock { server -> Bool in
        guard var conn = server.connections[connectionID], !conn.isClosing else { return false }
        guard conn.outboundBufferedBytes + framed.count <= configuration.maxOutboundQueueBytes
        else {
          return false
        }
        conn.outboundChunks.append(framed)
        conn.outboundBufferedBytes += framed.count
        server.connections[connectionID] = conn
        return true
      }
      guard enqueued else {
        // Bounded outbound queue exceeded: drop slow reader cleanly.
        closeConnectionOnQueue(id: connectionID)
        return
      }

      flushOutboundOnQueue(connectionID: connectionID)
    }

    private func flushOutboundOnQueue(connectionID: UUID) {
      while true {
        let nextChunk: (fd: Int32, chunk: Data, offset: Int)? = state.withLock { server in
          guard let conn = server.connections[connectionID], !conn.isClosing else { return nil }
          guard conn.outboundHeadIndex < conn.outboundChunks.count else { return nil }
          return (conn.fd, conn.outboundChunks[conn.outboundHeadIndex], conn.outboundHeadOffset)
        }
        guard let slice = nextChunk else {
          finishOutboundDrainOnQueue(connectionID: connectionID)
          return
        }

        let remaining = slice.chunk.count - slice.offset
        let (written, writeErrno): (Int, Int32) = slice.chunk.withUnsafeBytes { rawBuffer in
          guard let base = rawBuffer.baseAddress else { return (0, 0) }
          let rc = Darwin.write(slice.fd, base.advanced(by: slice.offset), remaining)
          return (rc, errno)
        }

        if written > 0 {
          let outcome: (isDrained: Bool, hasArmedTimer: Bool) = state.withLock { server in
            guard var conn = server.connections[connectionID], !conn.isClosing else {
              return (true, false)
            }
            conn.outboundHeadOffset += written
            conn.outboundBufferedBytes = max(0, conn.outboundBufferedBytes - written)
            if conn.outboundHeadIndex < conn.outboundChunks.count,
              conn.outboundHeadOffset >= conn.outboundChunks[conn.outboundHeadIndex].count
            {
              conn.outboundChunks[conn.outboundHeadIndex] = Data()
              conn.outboundHeadIndex += 1
              conn.outboundHeadOffset = 0
              if conn.outboundHeadIndex >= conn.outboundChunks.count {
                conn.outboundChunks.removeAll(keepingCapacity: false)
                conn.outboundHeadIndex = 0
              } else if conn.outboundHeadIndex >= 32
                && conn.outboundHeadIndex * 2 >= conn.outboundChunks.count
              {
                conn.outboundChunks.removeFirst(conn.outboundHeadIndex)
                conn.outboundHeadIndex = 0
              }
            }
            let drained = conn.outboundBufferedBytes == 0
            let hasTimer = conn.writeProgressTimer != nil
            server.connections[connectionID] = conn
            return (drained, hasTimer)
          }

          if outcome.isDrained {
            finishOutboundDrainOnQueue(connectionID: connectionID)
            return
          }
          if outcome.hasArmedTimer {
            // Made write progress while stalled: reset write progress deadline.
            resetWriteProgressTimerOnQueue(connectionID: connectionID)
          }
          continue
        }

        if written < 0 {
          if writeErrno == EINTR { continue }
          if writeErrno == EAGAIN || writeErrno == EWOULDBLOCK {
            // Only arm the write progress timer when the socket actually stalls on EAGAIN.
            armWriteProgressTimerOnQueue(connectionID: connectionID)
            ensureWriteSourceOnQueue(connectionID: connectionID)
            return
          }
        }

        closeConnectionOnQueue(id: connectionID)
        return
      }
    }

    private func ensureWriteSourceOnQueue(connectionID: UUID) {
      let target: (fd: Int32, closer: DescriptorCloser)? = state.withLock { server in
        guard let conn = server.connections[connectionID], !conn.isClosing,
          conn.writeSource == nil
        else {
          return nil
        }
        return (conn.fd, conn.descriptorCloser)
      }
      guard let target else { return }

      let writeSource = DispatchSource.makeWriteSource(fileDescriptor: target.fd, queue: queue)
      writeSource.setEventHandler { [weak self] in
        self?.flushOutboundOnQueue(connectionID: connectionID)
      }
      let closer = target.closer
      writeSource.setCancelHandler {
        closer.sourceDidCancel()
      }

      let attached = state.withLock { server -> Bool in
        guard var conn = server.connections[connectionID], !conn.isClosing,
          conn.writeSource == nil
        else {
          return false
        }
        conn.descriptorCloser.incrementSources()
        conn.writeSource = writeSource
        server.connections[connectionID] = conn
        return true
      }
      if attached {
        writeSource.resume()
      } else {
        // `incrementSources()` was NOT called, so avoid decrementing in cancel handler.
        writeSource.setCancelHandler {}
        Self.cancelUnresumed(writeSource)
      }
    }

    private func finishOutboundDrainOnQueue(connectionID: UUID) {
      let result:
        (
          writeSource: (any DispatchSourceWrite)?,
          timer: (any DispatchSourceTimer)?,
          shouldCloseAfterHalfClose: Bool,
          shouldArmIdleTimer: Bool
        ) = state.withLock { server in
          guard var conn = server.connections[connectionID] else {
            return (nil, nil, false, false)
          }
          let source = conn.writeSource
          let timer = conn.writeProgressTimer
          conn.writeSource = nil
          conn.writeProgressTimer = nil
          let isIdle = conn.inFlightTasks.isEmpty && conn.outboundBufferedBytes == 0
          let shouldClose = conn.peerDidHalfClose && isIdle
          let shouldArmIdle =
            !conn.peerDidHalfClose && isIdle
            && conn.peer.rateLimitBucket == .localUnverifiedBucket
          server.connections[connectionID] = conn
          return (source, timer, shouldClose, shouldArmIdle)
        }
      result.writeSource?.cancel()
      result.timer?.cancel()
      if result.shouldCloseAfterHalfClose {
        closeConnectionOnQueue(id: connectionID)
      } else if result.shouldArmIdleTimer {
        armUnverifiedIdleTimerOnQueue(connectionID: connectionID)
      }
    }

    private func armWriteProgressTimerOnQueue(connectionID: UUID) {
      let alreadyArmed = state.withLock { $0.connections[connectionID]?.writeProgressTimer != nil }
      guard !alreadyArmed else { return }
      resetWriteProgressTimerOnQueue(connectionID: connectionID)
    }

    private func resetWriteProgressTimerOnQueue(connectionID: UUID) {
      let canAttach = state.withLock { server -> Bool in
        guard let conn = server.connections[connectionID], !conn.isClosing else { return false }
        return true
      }
      guard canAttach else { return }

      let newTimer = makeOneShotTimer(deadline: configuration.writeProgressDeadline) {
        [weak self] in
        self?.closeConnectionOnQueue(id: connectionID)
      }

      let outcome: (attached: Bool, previous: (any DispatchSourceTimer)?) = state.withLock {
        server in
        guard var conn = server.connections[connectionID], !conn.isClosing else {
          return (false, nil)
        }
        let old = conn.writeProgressTimer
        conn.writeProgressTimer = newTimer
        server.connections[connectionID] = conn
        return (true, old)
      }

      if !outcome.attached {
        Self.cancelUnresumed(newTimer)
        return
      }
      outcome.previous?.cancel()
      newTimer.resume()
    }

    private func closeConnectionOnQueue(id connectionID: UUID) {
      let removed: ConnectionState? = state.withLock { server in
        guard var conn = server.connections.removeValue(forKey: connectionID) else { return nil }
        conn.isClosing = true
        return conn
      }
      guard let conn = removed else { return }

      conn.handshakeTimer?.cancel()
      conn.readFrameTimer?.cancel()
      conn.writeProgressTimer?.cancel()
      conn.idleTimer?.cancel()
      conn.halfCloseMonitorTimer?.cancel()
      for task in conn.inFlightTasks.values {
        task.cancel()
      }

      conn.readSource?.cancel()
      conn.writeSource?.cancel()
      // Release the connection pin held by `DescriptorCloser`. Once all attached sources have
      // cancelled, `DescriptorCloser` closes `fd` exactly once even if `self` has deallocated.
      conn.descriptorCloser.sourceDidCancel()

      if let onPeerDisconnected {
        let peer = conn.peer
        disconnectQueue.async {
          onPeerDisconnected(peer)
        }
      }
    }

    private static func cancelUnresumed(_ source: any DispatchSourceProtocol) {
      source.cancel()
      source.resume()
    }

    private func makeOneShotTimer(
      deadline: TimeInterval,
      handler: @escaping @Sendable () -> Void
    ) -> any DispatchSourceTimer {
      let timer = DispatchSource.makeTimerSource(queue: queue)
      let clampedSeconds: TimeInterval
      if deadline.isFinite {
        clampedSeconds = min(max(deadline, 0.001), 3600.0)
      } else {
        clampedSeconds = 5.0
      }
      let nanoseconds = max(1, Int(clampedSeconds * 1_000_000_000))
      timer.schedule(deadline: .now() + .nanoseconds(nanoseconds))
      timer.setEventHandler(handler: handler)
      return timer
    }

    private func runOnQueueSync<T>(_ body: () throws -> T) rethrows -> T {
      if DispatchQueue.getSpecific(key: queueKey) != nil {
        return try body()
      }
      return try queue.sync(execute: body)
    }

    // MARK: - Hardened POSIX Helpers

    private static let allowedSystemRootSymlinks: Set<String> = [
      "/tmp",
      "/var",
      "/etc",
    ]

    /// Probes whether the peer has closed its read end (`close(fd)` / process death) vs merely
    /// calling `shutdown(fd, SHUT_WR)` on a Darwin `AF_UNIX` stream socket. With `SO_NOSIGPIPE`
    /// configured, a 0-byte `send()` succeeds (`0`) on `SHUT_WR` and fails with `EPIPE` on close.
    private static func isPeerWriteSideClosed(_ fd: Int32) -> Bool {
      var dummy: UInt8 = 0
      let rc = Darwin.send(fd, &dummy, 0, 0)
      if rc < 0 {
        let code = errno
        return code == EPIPE || code == ECONNRESET || code == ENOTCONN || code == EBADF
      }
      return false
    }

    private static func rejectDisallowedSymlinkAncestors(
      forPath rawPath: String,
      requireAllExist: Bool
    ) throws {
      guard !rawPath.isEmpty, rawPath.hasPrefix("/"), !rawPath.utf8.contains(0) else {
        throw AgentControlSocketServerError.directoryOpenFailed(errno: EINVAL)
      }
      if rawPath.split(separator: "/").contains("..") {
        throw AgentControlSocketServerError.directorySymlinkOrNotDirectory(errno: ELOOP)
      }
      let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
      let parts = standardized.split(separator: "/").map(String.init)
      var current = ""
      for (index, part) in parts.enumerated() {
        current += "/" + part
        var st = stat()
        if Darwin.lstat(current, &st) != 0 {
          let code = errno
          if code == ENOENT && !requireAllExist {
            break
          }
          throw AgentControlSocketServerError.directoryOpenFailed(errno: code)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
          let normalized = current.precomposedStringWithCanonicalMapping.lowercased()
          if index == 0 && allowedSystemRootSymlinks.contains(normalized) {
            continue
          }
          throw AgentControlSocketServerError.directorySymlinkOrNotDirectory(errno: ELOOP)
        }
      }
    }

    private static func expectedCanonicalDirectoryPath(for standardizedPath: String) -> String {
      var trimmed = standardizedPath
      while trimmed.count > 1 && trimmed.hasSuffix("/") {
        trimmed.removeLast()
      }
      let lower = trimmed.precomposedStringWithCanonicalMapping.lowercased()
      for rootLink in allowedSystemRootSymlinks {
        if lower == rootLink || lower.hasPrefix(rootLink + "/") {
          var st = stat()
          if Darwin.lstat(rootLink, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
            let suffix = String(trimmed.dropFirst(rootLink.count))
            return "/private" + rootLink + suffix
          }
        }
      }
      return trimmed
    }

    private static func openHardenedDirectory(at directoryURL: URL) throws -> (Int32, String) {
      let dirPath = directoryURL.path
      let standardizedDirPath = directoryURL.standardizedFileURL.path
      try rejectDisallowedSymlinkAncestors(forPath: dirPath, requireAllExist: false)

      let parentURL = directoryURL.deletingLastPathComponent()
      if !parentURL.path.isEmpty && !FileManager.default.fileExists(atPath: parentURL.path) {
        do {
          try FileManager.default.createDirectory(
            at: parentURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
          )
        } catch {
          throw AgentControlSocketServerError.directoryCreationFailed(errno: EIO)
        }
      }

      if Darwin.mkdir(dirPath, 0o700) != 0 && errno != EEXIST {
        throw AgentControlSocketServerError.directoryCreationFailed(errno: errno)
      }

      try rejectDisallowedSymlinkAncestors(forPath: dirPath, requireAllExist: true)

      let dirFD = Darwin.open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard dirFD >= 0 else {
        let code = errno
        // On Darwin, open(..., O_DIRECTORY | O_NOFOLLOW) on a symlink returns ENOTDIR (20)
        // as well as ELOOP (62) depending on path structure; reject both explicitly.
        if code == ELOOP || code == ENOTDIR {
          throw AgentControlSocketServerError.directorySymlinkOrNotDirectory(errno: code)
        }
        throw AgentControlSocketServerError.directoryOpenFailed(errno: code)
      }

      var dirStat = stat()
      guard fstat(dirFD, &dirStat) == 0 else {
        let code = errno
        Darwin.close(dirFD)
        throw AgentControlSocketServerError.directoryOpenFailed(errno: code)
      }
      guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
        Darwin.close(dirFD)
        throw AgentControlSocketServerError.directoryNotDirectory
      }
      let expectedUID = geteuid()
      guard dirStat.st_uid == expectedUID else {
        Darwin.close(dirFD)
        throw AgentControlSocketServerError.directoryOwnershipMismatch(
          expected: expectedUID, actual: dirStat.st_uid)
      }

      do {
        try rejectDisallowedSymlinkAncestors(forPath: dirPath, requireAllExist: true)
      } catch {
        Darwin.close(dirFD)
        throw error
      }

      var pathBuffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
      let (getPathResult, getPathErrno): (Int32, Int32) = pathBuffer.withUnsafeMutableBytes {
        rawBuffer in
        guard let base = rawBuffer.baseAddress else { return (-1, EIO) }
        let rc = fcntl(dirFD, F_GETPATH, base)
        return (rc, errno)
      }
      guard getPathResult == 0 else {
        Darwin.close(dirFD)
        throw AgentControlSocketServerError.directoryCanonicalPathFailed(errno: getPathErrno)
      }
      let nulIndex = pathBuffer.firstIndex(of: 0) ?? pathBuffer.count
      let canonicalPath = String(decoding: pathBuffer[..<nulIndex], as: UTF8.self)
      let expectedCanonical = expectedCanonicalDirectoryPath(for: standardizedDirPath)
      guard canonicalPath == expectedCanonical else {
        Darwin.close(dirFD)
        throw AgentControlSocketServerError.directoryPathMismatch(
          expected: expectedCanonical, actual: canonicalPath)
      }

      guard fchmod(dirFD, 0o700) == 0 else {
        let code = errno
        Darwin.close(dirFD)
        throw AgentControlSocketServerError.directoryPermissionFailed(errno: code)
      }

      return (dirFD, canonicalPath)
    }

    private static func acquireLockFile(in dirFD: Int32) throws -> Int32 {
      let lockFD = Darwin.openat(
        dirFD, lockFilename, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
      guard lockFD >= 0 else {
        throw AgentControlSocketServerError.lockFileOpenFailed(errno: errno)
      }

      let expectedUID = geteuid()
      var lockStat = stat()
      guard fstat(lockFD, &lockStat) == 0 else {
        let code = errno
        Darwin.close(lockFD)
        throw AgentControlSocketServerError.lockFileOpenFailed(errno: code)
      }
      guard (lockStat.st_mode & S_IFMT) == S_IFREG,
        lockStat.st_nlink == 1,
        lockStat.st_uid == expectedUID
      else {
        Darwin.close(lockFD)
        throw AgentControlSocketServerError.lockFileInvalidMetadata
      }
      guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
        Darwin.close(lockFD)
        throw AgentControlSocketServerError.lockFileBusy
      }

      // Re-verify the directory entry still refers to the locked inode after flock() so an
      // unlink/replace race cannot leave us holding a lock on an orphaned file.
      var currentStat = stat()
      guard fstatat(dirFD, lockFilename, &currentStat, AT_SYMLINK_NOFOLLOW) == 0,
        (currentStat.st_mode & S_IFMT) == S_IFREG,
        currentStat.st_nlink == 1,
        currentStat.st_uid == expectedUID,
        currentStat.st_dev == lockStat.st_dev,
        currentStat.st_ino == lockStat.st_ino
      else {
        Darwin.close(lockFD)
        throw AgentControlSocketServerError.lockFileInvalidMetadata
      }
      guard fchmod(lockFD, 0o600) == 0 else {
        let code = errno
        Darwin.close(lockFD)
        throw AgentControlSocketServerError.lockFileOpenFailed(errno: code)
      }
      return lockFD
    }

    private static func bindAndPublishSocket(
      in dirFD: Int32,
      canonicalDirPath: String,
      finalName: String,
      backlog: Int32
    ) throws -> (listenFD: Int32, dev: dev_t, ino: ino_t) {
      let availableNameBytes =
        AgentControlSocketConfiguration.maxSunPathBytes - canonicalDirPath.utf8.count - 1
      guard availableNameBytes >= 3 else {
        throw AgentControlSocketServerError.socketPathTooLong(
          byteCount: canonicalDirPath.utf8.count + 4,
          maxBytes: AgentControlSocketConfiguration.maxSunPathBytes
        )
      }
      let tempNameBudget = min(10, availableNameBytes)

      let listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      guard listenFD >= 0 else {
        throw AgentControlSocketServerError.socketCreationFailed(errno: errno)
      }
      guard configureNonBlockingDescriptor(listenFD) else {
        let code = errno
        Darwin.close(listenFD)
        throw AgentControlSocketServerError.socketCreationFailed(errno: code)
      }

      var boundTempName: String?
      var lastBindErrno: Int32 = EEXIST

      for _ in 0..<16 {
        let candidateName: String
        do {
          candidateName = try makeRandomTempName(prefix: ".s", maxBytes: tempNameBudget)
        } catch {
          Darwin.close(listenFD)
          throw AgentControlSocketServerError.socketCreationFailed(errno: EIO)
        }
        let candidatePath = "\(canonicalDirPath)/\(candidateName)"
        let pathBytes = Array(candidatePath.utf8)
        guard pathBytes.count <= AgentControlSocketConfiguration.maxSunPathBytes else {
          Darwin.close(listenFD)
          throw AgentControlSocketServerError.socketPathTooLong(
            byteCount: pathBytes.count,
            maxBytes: AgentControlSocketConfiguration.maxSunPathBytes
          )
        }

        let (bindResult, bindErrno) = bindUnixSocket(listenFD, pathBytes: pathBytes)
        if bindResult == 0 {
          boundTempName = candidateName
          break
        }
        lastBindErrno = bindErrno
        if lastBindErrno != EADDRINUSE && lastBindErrno != EEXIST {
          Darwin.close(listenFD)
          throw AgentControlSocketServerError.socketBindFailed(errno: lastBindErrno)
        }
      }

      guard let tempName = boundTempName else {
        Darwin.close(listenFD)
        throw AgentControlSocketServerError.socketBindFailed(errno: lastBindErrno)
      }

      var unlinkTempOnError = true
      defer {
        if unlinkTempOnError {
          Darwin.unlinkat(dirFD, tempName, 0)
          Darwin.close(listenFD)
        }
      }

      guard fchmodat(dirFD, tempName, 0o600, AT_SYMLINK_NOFOLLOW) == 0 else {
        throw AgentControlSocketServerError.socketPermissionFailed(errno: errno)
      }

      guard Darwin.listen(listenFD, backlog) == 0 else {
        throw AgentControlSocketServerError.socketListenFailed(errno: errno)
      }

      var sockStat = stat()
      guard fstatat(dirFD, tempName, &sockStat, AT_SYMLINK_NOFOLLOW) == 0,
        (sockStat.st_mode & S_IFMT) == S_IFSOCK,
        sockStat.st_uid == geteuid()
      else {
        throw AgentControlSocketServerError.socketMetadataInvalid
      }

      guard Darwin.renameat(dirFD, tempName, dirFD, finalName) == 0 else {
        throw AgentControlSocketServerError.socketPublishFailed(errno: errno)
      }

      unlinkTempOnError = false
      return (listenFD, sockStat.st_dev, sockStat.st_ino)
    }

    private static func bindUnixSocket(_ fd: Int32, pathBytes: [UInt8]) -> (Int32, Int32) {
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
      guard pathBytes.count < pathCapacity else {
        return (-1, ENAMETOOLONG)
      }
      withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
        rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
        for (index, byte) in pathBytes.enumerated() {
          rawBuffer[index] = byte
        }
      }
      let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path) ?? 2
      let sockLength = socklen_t(pathOffset + pathBytes.count + 1)
      address.sun_len = UInt8(min(Int(sockLength), Int(UInt8.max)))
      return withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          let rc = Darwin.bind(fd, sockPtr, sockLength)
          return (rc, errno)
        }
      }
    }

    private static func configureNonBlockingDescriptor(_ fd: Int32) -> Bool {
      guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { return false }
      let flags = fcntl(fd, F_GETFL)
      guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
      var one: Int32 = 1
      guard
        setsockopt(
          fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
      else {
        return false
      }
      return true
    }

    private static func safeUnlinkSocket(
      in dirFD: Int32,
      name: String,
      expectedDev: dev_t,
      expectedIno: ino_t
    ) {
      var currentStat = stat()
      guard fstatat(dirFD, name, &currentStat, AT_SYMLINK_NOFOLLOW) == 0 else { return }
      guard currentStat.st_dev == expectedDev && currentStat.st_ino == expectedIno else { return }
      _ = Darwin.unlinkat(dirFD, name, 0)
    }

    private enum RecvOutcome {
      case bytes(Int)
      case eof
      case wouldBlock
      case ancillaryDataRejected
      case error
    }

    private static let controlBufferBytes = 1024

    /// Reads payload bytes via `recvmsg(2)` while inspecting ancillary control messages.
    /// Any received `SCM_RIGHTS` file descriptors are closed immediately and the connection
    /// is marked rejected.
    private static func receiveRejectingAncillaryData(
      from fd: Int32,
      into readBuffer: inout [UInt8]
    ) -> RecvOutcome {
      let controlBuffer = UnsafeMutableRawBufferPointer.allocate(
        byteCount: controlBufferBytes,
        alignment: MemoryLayout<cmsghdr>.alignment
      )
      defer { controlBuffer.deallocate() }

      while true {
        controlBuffer.initializeMemory(as: UInt8.self, repeating: 0)
        var msg = msghdr()
        let (bytesRead, recvErrno): (Int, Int32) = readBuffer.withUnsafeMutableBytes { dataRaw in
          var iov = iovec(iov_base: dataRaw.baseAddress, iov_len: dataRaw.count)
          return withUnsafeMutablePointer(to: &iov) { iovPtr in
            msg.msg_name = nil
            msg.msg_namelen = 0
            msg.msg_iov = iovPtr
            msg.msg_iovlen = 1
            msg.msg_control = controlBuffer.baseAddress
            msg.msg_controllen = socklen_t(controlBuffer.count)
            msg.msg_flags = 0
            let rc = Darwin.recvmsg(fd, &msg, 0)
            return (rc, errno)
          }
        }

        if bytesRead < 0 {
          if recvErrno == EINTR { continue }
          if recvErrno == EAGAIN || recvErrno == EWOULDBLOCK { return .wouldBlock }
          return .error
        }

        let controlLength = Int(msg.msg_controllen)
        let controlTruncated = (msg.msg_flags & MSG_CTRUNC) != 0
        if controlLength > 0 || controlTruncated {
          closeAllSCMRightsDescriptors(in: controlBuffer, length: controlLength)
          return .ancillaryDataRejected
        }

        if bytesRead == 0 {
          return .eof
        }
        return .bytes(bytesRead)
      }
    }

    /// Walks Darwin `cmsghdr` entries (`__DARWIN_ALIGN32` 4-byte alignment) and closes every
    /// file descriptor passed via `SOL_SOCKET` / `SCM_RIGHTS`.
    private static func closeAllSCMRightsDescriptors(
      in controlBuffer: UnsafeMutableRawBufferPointer,
      length: Int
    ) {
      let boundedLength = min(length, controlBuffer.count)
      let headerSize = align32(MemoryLayout<cmsghdr>.size)
      var offset = 0

      while offset + headerSize <= boundedLength {
        let header = controlBuffer.load(fromByteOffset: offset, as: cmsghdr.self)
        let cmsgLength = Int(header.cmsg_len)
        guard cmsgLength >= headerSize else { break }

        let endOffset = min(offset + cmsgLength, boundedLength)
        if header.cmsg_level == SOL_SOCKET && header.cmsg_type == SCM_RIGHTS {
          var fdOffset = offset + headerSize
          while fdOffset + MemoryLayout<Int32>.size <= endOffset {
            let receivedFD = controlBuffer.loadUnaligned(fromByteOffset: fdOffset, as: Int32.self)
            if receivedFD >= 0 {
              _ = Darwin.close(receivedFD)
            }
            fdOffset += MemoryLayout<Int32>.size
          }
        }

        let step = align32(cmsgLength)
        guard step > 0 else { break }
        offset += step
      }
    }

    private static func align32(_ size: Int) -> Int {
      (size + 3) & ~3
    }

    private static func writeEndpointFile(
      at endpointURL: URL,
      socketPath: String,
      pid: pid_t,
      channel: AgentReleaseChannel
    ) throws -> (dev: dev_t, ino: ino_t) {
      let endpointDirURL = endpointURL.deletingLastPathComponent()
      let endpointName = endpointURL.lastPathComponent
      guard !endpointName.isEmpty, endpointName != ".", endpointName != "..",
        !endpointName.contains("/")
      else {
        throw AgentControlSocketServerError.endpointWriteFailed(errno: EINVAL)
      }

      let (dirFD, _) = try openHardenedDirectory(at: endpointDirURL)
      defer { Darwin.close(dirFD) }

      let descriptor = AgentEndpointDescriptor(
        schemaVersion: AgentProtocolConstants.schemaVersion,
        socketPath: socketPath,
        pid: pid,
        startedAt: ISO8601DateFormatter().string(from: Date()),
        channel: channel.rawValue
      )
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let payload: Data
      do {
        payload = try encoder.encode(descriptor)
      } catch {
        throw AgentControlSocketServerError.endpointWriteFailed(errno: EIO)
      }

      var openedFD: Int32 = -1
      var chosenTempName = ""
      var lastErrno: Int32 = EEXIST
      for _ in 0..<16 {
        let candidateName: String
        do {
          candidateName = try makeRandomTempName(prefix: ".ep-", maxBytes: 16)
        } catch {
          throw AgentControlSocketServerError.endpointWriteFailed(errno: EIO)
        }
        let fd = Darwin.openat(
          dirFD, candidateName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 {
          openedFD = fd
          chosenTempName = candidateName
          break
        }
        lastErrno = errno
        if lastErrno != EEXIST {
          throw AgentControlSocketServerError.endpointWriteFailed(errno: lastErrno)
        }
      }
      guard openedFD >= 0 else {
        throw AgentControlSocketServerError.endpointWriteFailed(errno: lastErrno)
      }

      var cleanupTemp = true
      var closeTempFD = true
      defer {
        if closeTempFD {
          Darwin.close(openedFD)
        }
        if cleanupTemp {
          _ = Darwin.unlinkat(dirFD, chosenTempName, 0)
        }
      }

      guard fchmod(openedFD, 0o600) == 0 else {
        throw AgentControlSocketServerError.endpointWriteFailed(errno: errno)
      }
      try writeAll(payload, to: openedFD)
      if fcntl(openedFD, F_FULLFSYNC) != 0 {
        _ = fsync(openedFD)
      }

      var tempStat = stat()
      guard fstat(openedFD, &tempStat) == 0 else {
        throw AgentControlSocketServerError.endpointWriteFailed(errno: errno)
      }

      Darwin.close(openedFD)
      closeTempFD = false

      guard Darwin.renameat(dirFD, chosenTempName, dirFD, endpointName) == 0 else {
        throw AgentControlSocketServerError.endpointWriteFailed(errno: errno)
      }
      cleanupTemp = false
      _ = fsync(dirFD)
      return (tempStat.st_dev, tempStat.st_ino)
    }

    private static func safeUnlinkEndpointFile(
      at endpointURL: URL,
      expectedPID: pid_t,
      expectedSocketPath: String,
      expectedDev: dev_t,
      expectedIno: ino_t
    ) {
      let dirURL = endpointURL.deletingLastPathComponent()
      let name = endpointURL.lastPathComponent
      guard
        (try? rejectDisallowedSymlinkAncestors(forPath: dirURL.path, requireAllExist: true))
          != nil
      else {
        return
      }
      let dirFD = Darwin.open(dirURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard dirFD >= 0 else { return }
      defer { Darwin.close(dirFD) }

      let expectedUID = geteuid()
      var dirStat = stat()
      guard fstat(dirFD, &dirStat) == 0,
        (dirStat.st_mode & S_IFMT) == S_IFDIR,
        dirStat.st_uid == expectedUID
      else {
        return
      }

      // Open with O_NONBLOCK so an attacker-planted FIFO at `endpoint.json` can never deadlock.
      let fd = Darwin.openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
      guard fd >= 0 else { return }
      defer { Darwin.close(fd) }

      var fileStat = stat()
      guard fstat(fd, &fileStat) == 0,
        (fileStat.st_mode & S_IFMT) == S_IFREG,
        fileStat.st_uid == expectedUID,
        fileStat.st_nlink == 1,
        fileStat.st_dev == expectedDev,
        fileStat.st_ino == expectedIno,
        fileStat.st_size > 0,
        fileStat.st_size <= 64 * 1024
      else {
        return
      }

      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count > 0 {
          data.append(buffer, count: count)
          if data.count > 64 * 1024 { return }
        } else if count == 0 {
          break
        } else if errno == EINTR {
          continue
        } else {
          return
        }
      }

      guard let descriptor = try? JSONDecoder().decode(AgentEndpointDescriptor.self, from: data),
        descriptor.pid == expectedPID,
        descriptor.socketPath == expectedSocketPath
      else {
        return
      }

      var currentStat = stat()
      guard fstatat(dirFD, name, &currentStat, AT_SYMLINK_NOFOLLOW) == 0,
        currentStat.st_dev == expectedDev,
        currentStat.st_ino == expectedIno,
        currentStat.st_nlink == 1
      else {
        return
      }

      _ = Darwin.unlinkat(dirFD, name, 0)
    }

    private static func writeAll(_ data: Data, to fd: Int32) throws {
      try data.withUnsafeBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return }
        var offset = 0
        while offset < rawBuffer.count {
          let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
          if written < 0 {
            let code = errno
            if code == EINTR { continue }
            throw AgentControlSocketServerError.endpointWriteFailed(errno: code)
          }
          guard written > 0 else {
            throw AgentControlSocketServerError.endpointWriteFailed(errno: EIO)
          }
          offset += written
        }
      }
    }

    private static func makeRandomTempName(prefix: String, maxBytes: Int) throws -> String {
      let hexDigits = max(1, maxBytes - prefix.utf8.count)
      let byteCount = (hexDigits + 1) / 2
      var bytes = [UInt8](repeating: 0, count: byteCount)
      let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
      guard status == errSecSuccess else {
        throw AgentControlSocketServerError.socketCreationFailed(errno: EIO)
      }
      let hex = bytes.map { String(format: "%02x", $0) }.joined()
      return prefix + String(hex.prefix(hexDigits))
    }
  }

  /// Reference-counted file descriptor closer captured strongly by dispatch source cancel handlers
  /// so `Darwin.close(fd)` always runs once all active sources and the connection pin complete,
  /// even after `AgentControlSocketServer` deallocates.
  private final class DescriptorCloser: Sendable {
    private struct State {
      var fd: Int32
      var activeSources: Int
    }

    private let state: Mutex<State>

    init(fd: Int32, initialSources: Int) {
      self.state = Mutex(State(fd: fd, activeSources: initialSources))
    }

    func incrementSources() {
      state.withLock { $0.activeSources += 1 }
    }

    func sourceDidCancel() {
      let fdToClose: Int32? = state.withLock { current in
        current.activeSources = max(0, current.activeSources - 1)
        if current.activeSources == 0 && current.fd >= 0 {
          let fd = current.fd
          current.fd = -1
          return fd
        }
        return nil
      }
      if let fdToClose {
        Darwin.close(fdToClose)
      }
    }
  }

  private struct SchemaVersionProbe: Decodable {
    let schemaVersion: Int?
    let id: JSONRPCID?
  }

  private struct ServerState {
    var isRunning = false
    var runGeneration: UInt64 = 0
    var dirFD: Int32 = -1
    var lockFD: Int32 = -1
    var listenFD: Int32 = -1
    var finalSocketName: String?
    var ownDev: dev_t = 0
    var ownIno: ino_t = 0
    var publishedSocketPath: String?
    var endpointFileURL: URL?
    var endpointDev: dev_t = 0
    var endpointIno: ino_t = 0
    var ownerPID: pid_t = 0
    var acceptSource: (any DispatchSourceRead)?
    var pendingVerifications = 0
    var connections: [UUID: ConnectionState] = [:]
  }

  private struct ConnectionState {
    let id: UUID
    let fd: Int32
    let descriptorCloser: DescriptorCloser
    let peer: VerifiedAgentPeer
    var frameReader: AgentFrameReader
    var hasCompletedFirstRequest = false
    var peerDidHalfClose = false
    var isClosing = false
    var outboundChunks: [Data] = []
    var outboundHeadIndex = 0
    var outboundHeadOffset = 0
    var outboundBufferedBytes = 0
    var readSource: (any DispatchSourceRead)?
    var writeSource: (any DispatchSourceWrite)?
    var handshakeTimer: (any DispatchSourceTimer)?
    var readFrameTimer: (any DispatchSourceTimer)?
    var writeProgressTimer: (any DispatchSourceTimer)?
    var idleTimer: (any DispatchSourceTimer)?
    var halfCloseMonitorTimer: (any DispatchSourceTimer)?
    var inFlightTasks: [UUID: Task<Void, Never>] = [:]
  }
#endif
