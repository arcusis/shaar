// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import CryptoKit
  import Darwin
  import Foundation
  import Security
  import ShaarAgentProtocol
  import Synchronization

  /// Errors from the integrity key and two-phase anti-rollback anchor provider.
  public enum AgentIntegrityKeyError: Error, Equatable, Sendable {
    case keyNotFound
    case invalidKeyLength(Int)
    case invalidAnchorData
    case randomGenerationFailed(OSStatus)
    case keychainFailure(OSStatus)
  }

  /// Two-phase Keychain anti-rollback anchor persisted alongside the HMAC-SHA256 key.
  ///
  /// For additive grants, Phase 1 writes `(generation, digestHex, pendingGeneration, pendingDigestHex)`
  /// after staging and `F_FULLFSYNC`ing the temp file and before `renameat()`. Phase 2 clears the
  /// pending fields after `renameat()` completes. For revocations and permission/lifetime downgrades,
  /// the anchor advances directly to `(nextGeneration, nextDigestHex)` with no fallback to the prior
  /// generation so a crash can never resurrect a revoked or downgraded grant.
  public struct AgentIntegrityAnchor: Codable, Equatable, Sendable {
    public let generation: UInt64
    public let digestHex: String
    public let pendingGeneration: UInt64?
    public let pendingDigestHex: String?

    public init(
      generation: UInt64,
      digestHex: String,
      pendingGeneration: UInt64? = nil,
      pendingDigestHex: String? = nil
    ) {
      self.generation = generation
      self.digestHex = digestHex
      self.pendingGeneration = pendingGeneration
      self.pendingDigestHex = pendingDigestHex
    }
  }

  /// Pluggable provider for the 256-bit HMAC-SHA256 integrity key and anti-rollback anchor.
  public protocol AgentIntegrityKeyProvider: Sendable {
    func loadOrCreateKey(createIfMissing: Bool) throws -> Data
    func loadAnchor() throws -> AgentIntegrityAnchor?
    func saveAnchor(_ anchor: AgentIntegrityAnchor) throws
  }

  /// Production integrity provider backed by the macOS legacy Login Keychain
  /// (`kSecUseDataProtectionKeychain: false`) for Developer ID builds.
  public final class KeychainAgentIntegrityKeyProvider: AgentIntegrityKeyProvider, Sendable {
    public static let defaultService = "com.arcusis.browser.ai-control.integrity"
    private static let keyAccount = "approvals-hmac-key"
    private static let anchorAccount = "approvals-anchor"
    private static let keyLength = 32

    private let service: String

    public init(service: String = defaultService) {
      self.service = service
    }

    public func loadOrCreateKey(createIfMissing: Bool) throws -> Data {
      if let existing = try readItem(account: Self.keyAccount) {
        guard existing.count == Self.keyLength else {
          throw AgentIntegrityKeyError.invalidKeyLength(existing.count)
        }
        return existing
      }

      guard createIfMissing else {
        throw AgentIntegrityKeyError.keyNotFound
      }

      var bytes = [UInt8](repeating: 0, count: Self.keyLength)
      let randomStatus = SecRandomCopyBytes(kSecRandomDefault, Self.keyLength, &bytes)
      guard randomStatus == errSecSuccess else {
        throw AgentIntegrityKeyError.randomGenerationFailed(randomStatus)
      }
      let newKey = Data(bytes)

      do {
        try addItem(account: Self.keyAccount, data: newKey)
        return newKey
      } catch AgentIntegrityKeyError.keychainFailure(let status)
        where status == errSecDuplicateItem
      {
        if let raced = try readItem(account: Self.keyAccount), raced.count == Self.keyLength {
          return raced
        }
        throw AgentIntegrityKeyError.keychainFailure(status)
      }
    }

    public func loadAnchor() throws -> AgentIntegrityAnchor? {
      guard let data = try readItem(account: Self.anchorAccount) else {
        return nil
      }
      do {
        return try JSONDecoder().decode(AgentIntegrityAnchor.self, from: data)
      } catch {
        throw AgentIntegrityKeyError.invalidAnchorData
      }
    }

    public func saveAnchor(_ anchor: AgentIntegrityAnchor) throws {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let data: Data
      do {
        data = try encoder.encode(anchor)
      } catch {
        throw AgentIntegrityKeyError.invalidAnchorData
      }
      try upsertItem(account: Self.anchorAccount, data: data)
    }

    private func baseQuery(account: String) -> [String: Any] {
      [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecUseDataProtectionKeychain as String: false,
      ]
    }

    private func readItem(account: String) throws -> Data? {
      var query = baseQuery(account: account)
      query[kSecReturnData as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitOne

      var item: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &item)
      if status == errSecItemNotFound {
        return nil
      }
      guard status == errSecSuccess else {
        throw AgentIntegrityKeyError.keychainFailure(status)
      }
      guard let data = item as? Data else {
        throw AgentIntegrityKeyError.keychainFailure(errSecDecode)
      }
      return data
    }

    private func addItem(account: String, data: Data) throws {
      var query = baseQuery(account: account)
      query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      query[kSecValueData as String] = data
      let status = SecItemAdd(query as CFDictionary, nil)
      guard status == errSecSuccess else {
        throw AgentIntegrityKeyError.keychainFailure(status)
      }
    }

    private func upsertItem(account: String, data: Data) throws {
      let query = baseQuery(account: account)
      let update: [String: Any] = [kSecValueData as String: data]
      let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
      if updateStatus == errSecSuccess {
        return
      }
      if updateStatus == errSecItemNotFound {
        do {
          try addItem(account: account, data: data)
          return
        } catch AgentIntegrityKeyError.keychainFailure(let addStatus)
          where addStatus == errSecDuplicateItem
        {
          let retryStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
          if retryStatus == errSecSuccess {
            return
          }
          throw AgentIntegrityKeyError.keychainFailure(retryStatus)
        }
      }
      throw AgentIntegrityKeyError.keychainFailure(updateStatus)
    }
  }

  /// Deterministic in-memory integrity provider for unit tests (never touches macOS Keychain).
  public final class InMemoryAgentIntegrityKeyProvider: AgentIntegrityKeyProvider, Sendable {
    private struct Storage {
      var key: Data?
      var anchor: AgentIntegrityAnchor?
    }

    private let storage: Mutex<Storage>

    public init(initialKey: Data? = nil, initialAnchor: AgentIntegrityAnchor? = nil) {
      self.storage = Mutex(Storage(key: initialKey, anchor: initialAnchor))
    }

    public func loadOrCreateKey(createIfMissing: Bool) throws -> Data {
      try storage.withLock { state in
        if let existing = state.key {
          guard existing.count == 32 else {
            throw AgentIntegrityKeyError.invalidKeyLength(existing.count)
          }
          return existing
        }
        guard createIfMissing else {
          throw AgentIntegrityKeyError.keyNotFound
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, 32, &bytes)
        guard status == errSecSuccess else {
          throw AgentIntegrityKeyError.randomGenerationFailed(status)
        }
        let generated = Data(bytes)
        state.key = generated
        return generated
      }
    }

    public func loadAnchor() throws -> AgentIntegrityAnchor? {
      storage.withLock { $0.anchor }
    }

    public func saveAnchor(_ anchor: AgentIntegrityAnchor) throws {
      storage.withLock { $0.anchor = anchor }
    }
  }

  /// Composite lookup key identifying a `(peerKey, profileID)` approval entry.
  public struct AgentApprovalKey: Hashable, Sendable {
    public let peerKey: AgentPeerKey
    public let profileID: UUID

    public init(peerKey: AgentPeerKey, profileID: UUID) {
      self.peerKey = peerKey
      self.profileID = profileID
    }
  }

  /// A per-profile AI agent permission grant with an explicit lifetime (`.untilQuit` kept strictly
  /// in memory, or `.always` persisted in HMAC-signed `approvals.json`).
  public struct AgentPersistentApproval: Codable, Equatable, Sendable {
    public let peerKey: AgentPeerKey
    public let profileID: UUID
    public let level: AgentPermissionLevel
    public let lifetime: AgentApprovalLifetime
    public let displayName: String
    public let grantedAt: Date
    public let updatedAt: Date

    public init(
      peerKey: AgentPeerKey,
      profileID: UUID,
      level: AgentPermissionLevel,
      displayName: String,
      grantedAt: Date = Date(),
      updatedAt: Date = Date(),
      lifetime: AgentApprovalLifetime = .always
    ) {
      self.peerKey = peerKey
      self.profileID = profileID
      self.level = level
      self.displayName = displayName
      self.grantedAt = grantedAt
      self.updatedAt = updatedAt
      self.lifetime = lifetime
    }

    private enum CodingKeys: String, CodingKey {
      case peerKey
      case profileID
      case level
      case lifetime
      case displayName
      case grantedAt
      case updatedAt
    }

    public init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      peerKey = try container.decode(AgentPeerKey.self, forKey: .peerKey)
      profileID = try container.decode(UUID.self, forKey: .profileID)
      level = try container.decode(AgentPermissionLevel.self, forKey: .level)
      lifetime =
        try container.decodeIfPresent(AgentApprovalLifetime.self, forKey: .lifetime) ?? .always
      displayName = try container.decode(String.self, forKey: .displayName)
      grantedAt = try container.decode(Date.self, forKey: .grantedAt)
      updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    /// Returns a copy with updated `lifetime` and `updatedAt` timestamp.
    public func withLifetime(
      _ newLifetime: AgentApprovalLifetime,
      updatedAt: Date = Date()
    ) -> AgentPersistentApproval {
      AgentPersistentApproval(
        peerKey: peerKey,
        profileID: profileID,
        level: level,
        displayName: displayName,
        grantedAt: grantedAt,
        updatedAt: updatedAt,
        lifetime: newLifetime
      )
    }
  }

  /// Errors surfaced by `AgentControlStore` during persistence or activity-log operations.
  public enum AgentControlStoreError: Error, Equatable, Sendable {
    case peerNotEligibleForPersistentApproval
    case symlinkRefused(String)
    case directoryOpenFailed(errno: Int32)
    case directoryOwnershipMismatch(expected: uid_t, actual: uid_t)
    case invalidFileMetadata
    case fileOperationFailed(errno: Int32)
    case encodingFailed
    case integrityProviderFailed(String)
  }

  /// Durable, Keychain-integrity-verified store for AI control approvals and local rotating JSONL
  /// activity logs under `<appSupport>/ai-control/`.
  ///
  /// - `.untilQuit` approvals are stored strictly in memory for the current process lifetime and
  ///   are never written to `approvals.json`.
  /// - `.always` approvals (for verified team apps and explicitly approved authenticated Shaar CLI
  ///   shared buckets) are persisted in HMAC-SHA256-authenticated `approvals.json` anchored in the
  ///   Keychain.
  /// - Never uses `SnapshotFile` or `.backup` auto-restore for `approvals.json`: reads directly
  ///   via `O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK` and verifies SHA-256 digest before
  ///   parsing JSON, plus HMAC-SHA256 and the Keychain anti-rollback anchor.
  public final class AgentControlStore: Sendable {
    public static let approvalsFilename = "approvals.json"
    public static let activityFilename = "activity.jsonl"
    public static let rotatedActivityFilename = "activity.1.jsonl"
    public static let defaultMaxActivityFileBytes = 2 * 1024 * 1024
    private static let maxApprovalsFileBytes = 4 * 1024 * 1024
    private static let maxActivityReadBytes = 8 * 1024 * 1024
    private static let envelopeVersion = 1
    private static let macDomainTag = Data("shaar-ai-approvals-v1\0".utf8)

    private struct StoreState {
      var persistedApprovals: [AgentPersistentApproval] = []
      var sessionApprovals: [AgentPersistentApproval] = []
      var currentGeneration: UInt64 = 0
      var storageWarning: String?
    }

    public let directoryURL: URL
    public let maxActivityFileBytes: Int
    private let keyProvider: any AgentIntegrityKeyProvider
    private let state = Mutex(StoreState())

    public init(
      directoryURL: URL,
      keyProvider: any AgentIntegrityKeyProvider = KeychainAgentIntegrityKeyProvider(),
      maxActivityFileBytes: Int = defaultMaxActivityFileBytes
    ) {
      self.directoryURL = directoryURL
      self.keyProvider = keyProvider
      self.maxActivityFileBytes = max(1, maxActivityFileBytes)
      reloadApprovals()
    }

    /// Returns `true` when `peerKey` is permitted to persist `.always` approvals across launches
    /// (verified team-signed desktop apps, or authenticated Shaar CLI shared buckets).
    public static func isEligibleForAlwaysLifetime(_ peerKey: AgentPeerKey) -> Bool {
      peerKey.isVerifiedCodeIdentity || AgentPeerVerifier.isSharedCLIBucketKey(peerKey)
    }

    /// Non-nil when approvals failed integrity, rollback, symlink, or format verification.
    public var storageWarning: String? {
      state.withLock { $0.storageWarning }
    }

    /// Latest verified or persisted monotonic generation counter.
    public var currentGeneration: UInt64 {
      state.withLock { $0.currentGeneration }
    }

    /// All active approvals (persisted `.always` + in-memory `.untilQuit`).
    public func approvals() -> [AgentPersistentApproval] {
      state.withLock { $0.persistedApprovals + $0.sessionApprovals }
    }

    /// Persisted `.always` approvals currently backed by `approvals.json`.
    public func persistedApprovals() -> [AgentPersistentApproval] {
      state.withLock { $0.persistedApprovals }
    }

    /// Session-scoped `.untilQuit` approvals held strictly in memory until Shaar quits.
    public func sessionApprovals() -> [AgentPersistentApproval] {
      state.withLock { $0.sessionApprovals }
    }

    public func approvals(for profileID: UUID) -> [AgentPersistentApproval] {
      state.withLock { store in
        (store.persistedApprovals + store.sessionApprovals).filter { $0.profileID == profileID }
      }
    }

    public func approval(
      for peerKey: AgentPeerKey,
      profileID: UUID
    ) -> AgentPersistentApproval? {
      state.withLock { store in
        if let persisted = store.persistedApprovals.first(where: {
          $0.peerKey == peerKey && $0.profileID == profileID
        }) {
          return persisted
        }
        return store.sessionApprovals.first {
          $0.peerKey == peerKey && $0.profileID == profileID
        }
      }
    }

    /// Reloads `approvals.json` directly via `O_NOFOLLOW | O_NONBLOCK`, verifies the SHA-256
    /// digest against the Keychain anchor BEFORE running `JSONDecoder`, then validates nesting
    /// depth, HMAC-SHA256, and anti-rollback generation. Fails closed (zero grants +
    /// `storageWarning`) on tamper, rollback, symlink, missing committed file, recovery failure,
    /// or corruption. Never restores any `.backup`.
    public func reloadApprovals() {
      state.withLock { store in
        let anchor: AgentIntegrityAnchor?
        do {
          anchor = try keyProvider.loadAnchor()
        } catch {
          store.persistedApprovals = []
          store.sessionApprovals = []
          store.storageWarning =
            "AI control integrity anchor could not be loaded; persistent approvals were cleared."
          return
        }

        let committedGeneration = anchor?.generation ?? 0
        let highestKnownGeneration = max(committedGeneration, anchor?.pendingGeneration ?? 0)

        let dirFD: Int32
        do {
          guard let opened = try openExistingHardenedDirectoryIfPresent() else {
            store.persistedApprovals = []
            if let anchor, anchor.generation == 0, anchor.pendingGeneration != nil {
              do {
                try keyProvider.saveAnchor(AgentIntegrityAnchor(generation: 0, digestHex: ""))
                store.currentGeneration = 0
                store.storageWarning = nil
              } catch {
                store.sessionApprovals = []
                store.currentGeneration = highestKnownGeneration
                store.storageWarning =
                  "AI control integrity anchor could not be finalized; persistent approvals were cleared."
              }
            } else {
              if committedGeneration > 0 {
                store.sessionApprovals = []
              }
              store.currentGeneration = highestKnownGeneration
              store.storageWarning =
                committedGeneration > 0
                ? "AI control approvals directory is missing; persistent approvals were cleared."
                : nil
            }
            return
          }
          dirFD = opened
        } catch {
          store.persistedApprovals = []
          store.sessionApprovals = []
          store.currentGeneration = highestKnownGeneration
          store.storageWarning =
            "AI control directory failed security checks; persistent approvals were cleared."
          return
        }
        defer { Darwin.close(dirFD) }

        let fileBytes: Data?
        do {
          fileBytes = try readRegularFileNoFollow(
            in: dirFD,
            name: Self.approvalsFilename,
            maxBytes: Self.maxApprovalsFileBytes,
            enforceOwnerOnlyPermissions: true
          )
        } catch {
          store.persistedApprovals = []
          store.sessionApprovals = []
          store.currentGeneration = highestKnownGeneration
          store.storageWarning =
            "Saved AI control approvals failed file safety checks; persistent approvals were cleared."
          return
        }

        guard let fileBytes else {
          store.persistedApprovals = []
          if let anchor, anchor.generation == 0, anchor.pendingGeneration != nil {
            // Crash before the very first renameat(): recover to empty state, failing closed if
            // the Keychain anchor cannot be cleaned.
            do {
              try keyProvider.saveAnchor(AgentIntegrityAnchor(generation: 0, digestHex: ""))
              store.currentGeneration = 0
              store.storageWarning = nil
            } catch {
              store.sessionApprovals = []
              store.currentGeneration = highestKnownGeneration
              store.storageWarning =
                "AI control integrity anchor could not be finalized; persistent approvals were cleared."
            }
          } else {
            if committedGeneration > 0 {
              store.sessionApprovals = []
            }
            store.currentGeneration = highestKnownGeneration
            store.storageWarning =
              committedGeneration > 0
              ? "Saved AI control approvals were missing; persistent approvals were cleared."
              : nil
          }
          return
        }

        guard let anchor else {
          store.persistedApprovals = []
          store.sessionApprovals = []
          store.currentGeneration = 0
          store.storageWarning =
            "Saved AI control approvals lack a Keychain integrity anchor; persistent approvals were cleared."
          return
        }

        // Verify SHA-256 digest against the Keychain anchor BEFORE running JSONDecoder on disk bytes.
        let fileDigestHex = Self.sha256Hex(fileBytes)
        let digestMatchesPending =
          anchor.pendingGeneration != nil && anchor.pendingDigestHex == fileDigestHex
        let digestMatchesCommitted =
          anchor.generation > 0 && anchor.digestHex == fileDigestHex

        guard digestMatchesPending || digestMatchesCommitted else {
          store.persistedApprovals = []
          store.sessionApprovals = []
          store.currentGeneration = highestKnownGeneration
          store.storageWarning =
            "Saved AI control approvals failed rollback or digest verification; persistent approvals were cleared."
          return
        }

        do {
          guard
            validateJSONNestingDepth(fileBytes, maxDepth: AgentProtocolConstants.maxNestingDepth)
          else {
            throw AgentControlStoreError.invalidFileMetadata
          }
          let envelope = try JSONDecoder().decode(ApprovalsEnvelope.self, from: fileBytes)
          guard envelope.version == Self.envelopeVersion else {
            throw AgentControlStoreError.invalidFileMetadata
          }

          let matchedPending =
            digestMatchesPending && anchor.pendingGeneration == envelope.generation
          let matchedCommitted =
            digestMatchesCommitted && anchor.generation == envelope.generation

          guard matchedPending || matchedCommitted else {
            store.persistedApprovals = []
            store.sessionApprovals = []
            store.currentGeneration = highestKnownGeneration
            store.storageWarning =
              "Saved AI control approvals failed rollback or digest verification; persistent approvals were cleared."
            return
          }

          let key = try keyProvider.loadOrCreateKey(createIfMissing: false)
          guard let payloadBytes = Data(base64Encoded: envelope.payloadBase64),
            let macBytes = Self.hexDecode(envelope.hmacHex)
          else {
            throw AgentControlStoreError.invalidFileMetadata
          }

          let macInput = Self.makeMACInput(
            version: envelope.version,
            generation: envelope.generation,
            payloadBytes: payloadBytes
          )
          let symmetricKey = SymmetricKey(data: key)
          guard
            HMAC<SHA256>.isValidAuthenticationCode(
              macBytes, authenticating: macInput, using: symmetricKey)
          else {
            store.persistedApprovals = []
            store.sessionApprovals = []
            store.currentGeneration = max(highestKnownGeneration, envelope.generation)
            store.storageWarning =
              "Saved AI control approvals failed integrity verification; persistent approvals were cleared."
            return
          }

          guard
            validateJSONNestingDepth(payloadBytes, maxDepth: AgentProtocolConstants.maxNestingDepth)
          else {
            throw AgentControlStoreError.invalidFileMetadata
          }
          let payload = try JSONDecoder().decode(ApprovalsPayload.self, from: payloadBytes)
          let eligibleGrants = payload.approvals
            .filter { Self.isEligibleForAlwaysLifetime($0.peerKey) }
            .map { $0.lifetime == .always ? $0 : $0.withLifetime(.always, updatedAt: $0.updatedAt) }

          // Complete Phase 2 if recovering from a crash between Phase 1 and Phase 2.
          // Never silently swallow anchor recovery failure: fail closed with storageWarning.
          if matchedPending {
            let finalized = AgentIntegrityAnchor(
              generation: envelope.generation,
              digestHex: fileDigestHex
            )
            do {
              try keyProvider.saveAnchor(finalized)
            } catch {
              store.persistedApprovals = []
              store.sessionApprovals = []
              store.currentGeneration = max(highestKnownGeneration, envelope.generation)
              store.storageWarning =
                "AI control integrity anchor could not be finalized; persistent approvals were cleared."
              return
            }
          } else if anchor.pendingGeneration != nil {
            let cleaned = AgentIntegrityAnchor(
              generation: anchor.generation,
              digestHex: anchor.digestHex
            )
            do {
              try keyProvider.saveAnchor(cleaned)
            } catch {
              store.persistedApprovals = []
              store.sessionApprovals = []
              store.currentGeneration = highestKnownGeneration
              store.storageWarning =
                "AI control integrity anchor could not be updated; persistent approvals were cleared."
              return
            }
          }

          store.persistedApprovals = eligibleGrants
          store.currentGeneration = envelope.generation
          store.storageWarning = nil
        } catch {
          store.persistedApprovals = []
          store.sessionApprovals = []
          store.currentGeneration = highestKnownGeneration
          store.storageWarning =
            "Saved AI control approvals are unreadable or tampered; persistent approvals were cleared."
        }
      }
    }

    /// Upserts an approval respecting its `lifetime`:
    /// - `.untilQuit`: stored strictly in memory (removing any previous `.always` record from
    ///   `approvals.json` with a direct revocation anchor).
    /// - `.always`: persisted in HMAC-signed `approvals.json` for eligible peers (verified desktop
    ///   apps or authenticated Shaar CLI shared buckets).
    public func grantApproval(_ approval: AgentPersistentApproval) throws {
      switch approval.lifetime {
      case .untilQuit:
        try state.withLock { store in
          let existedInPersisted = store.persistedApprovals.contains {
            $0.peerKey == approval.peerKey && $0.profileID == approval.profileID
          }
          if existedInPersisted {
            let updatedPersisted = store.persistedApprovals.filter {
              !($0.peerKey == approval.peerKey && $0.profileID == approval.profileID)
            }
            try persistApprovalsLocked(
              &store, updatedApprovals: updatedPersisted, isRevocation: true)
          }
          store.sessionApprovals.removeAll {
            $0.peerKey == approval.peerKey && $0.profileID == approval.profileID
          }
          store.sessionApprovals.append(approval)
        }

      case .always:
        guard Self.isEligibleForAlwaysLifetime(approval.peerKey) else {
          throw AgentControlStoreError.peerNotEligibleForPersistentApproval
        }
        try state.withLock { store in
          let existingPersisted = store.persistedApprovals.first {
            $0.peerKey == approval.peerKey && $0.profileID == approval.profileID
          }
          let isDowngrade =
            existingPersisted.map { !approval.level.satisfies($0.level) } ?? false
          var updated = store.persistedApprovals.filter {
            !($0.peerKey == approval.peerKey && $0.profileID == approval.profileID)
          }
          updated.append(approval)
          try persistApprovalsLocked(
            &store, updatedApprovals: updated, isRevocation: isDowngrade)
          store.sessionApprovals.removeAll {
            $0.peerKey == approval.peerKey && $0.profileID == approval.profileID
          }
        }
      }
    }

    /// Updates an existing approval's lifetime between `.untilQuit` and `.always`, immediately
    /// synchronizing in-memory state and `approvals.json`.
    public func setLifetime(
      _ lifetime: AgentApprovalLifetime,
      for key: AgentApprovalKey,
      now: Date = Date()
    ) throws {
      try setLifetime(lifetime, peerKey: key.peerKey, profileID: key.profileID, now: now)
    }

    /// Updates an existing approval's lifetime between `.untilQuit` and `.always`, immediately
    /// synchronizing in-memory state and `approvals.json`.
    public func setLifetime(
      _ lifetime: AgentApprovalLifetime,
      for peerKey: AgentPeerKey,
      profileID: UUID,
      now: Date = Date()
    ) throws {
      try setLifetime(lifetime, peerKey: peerKey, profileID: profileID, now: now)
    }

    /// Updates an existing approval's lifetime between `.untilQuit` and `.always`, immediately
    /// synchronizing in-memory state and `approvals.json`.
    public func setLifetime(
      _ lifetime: AgentApprovalLifetime,
      peerKey: AgentPeerKey,
      profileID: UUID,
      now: Date = Date()
    ) throws {
      try state.withLock { store in
        if let persistedIndex = store.persistedApprovals.firstIndex(where: {
          $0.peerKey == peerKey && $0.profileID == profileID
        }) {
          let existing = store.persistedApprovals[persistedIndex]
          guard existing.lifetime != lifetime else { return }
          // Switching from `.always` to `.untilQuit`: remove from disk using a direct revocation
          // anchor so an attacker cannot replay the old `.always` file, then retain in memory.
          var updatedPersisted = store.persistedApprovals
          updatedPersisted.remove(at: persistedIndex)
          try persistApprovalsLocked(
            &store, updatedApprovals: updatedPersisted, isRevocation: true)
          store.sessionApprovals.removeAll {
            $0.peerKey == peerKey && $0.profileID == profileID
          }
          store.sessionApprovals.append(existing.withLifetime(.untilQuit, updatedAt: now))
          return
        }

        if let sessionIndex = store.sessionApprovals.firstIndex(where: {
          $0.peerKey == peerKey && $0.profileID == profileID
        }) {
          let existing = store.sessionApprovals[sessionIndex]
          guard existing.lifetime != lifetime else { return }
          // Switching from `.untilQuit` to `.always`: verify eligibility and persist to disk.
          guard Self.isEligibleForAlwaysLifetime(peerKey) else {
            throw AgentControlStoreError.peerNotEligibleForPersistentApproval
          }
          let promoted = existing.withLifetime(.always, updatedAt: now)
          var updatedPersisted = store.persistedApprovals.filter {
            !($0.peerKey == peerKey && $0.profileID == profileID)
          }
          updatedPersisted.append(promoted)
          try persistApprovalsLocked(
            &store, updatedApprovals: updatedPersisted, isRevocation: false)
          store.sessionApprovals.removeAll {
            $0.peerKey == peerKey && $0.profileID == profileID
          }
        }
      }
    }

    public func revokeApproval(peerKey: AgentPeerKey, profileID: UUID) throws {
      try state.withLock { store in
        store.sessionApprovals.removeAll {
          $0.peerKey == peerKey && $0.profileID == profileID
        }
        let hadPersisted = store.persistedApprovals.contains {
          $0.peerKey == peerKey && $0.profileID == profileID
        }
        guard hadPersisted else { return }
        let updated = store.persistedApprovals.filter {
          !($0.peerKey == peerKey && $0.profileID == profileID)
        }
        try persistApprovalsLocked(&store, updatedApprovals: updated, isRevocation: true)
      }
    }

    public func revokeAllApprovals(for profileID: UUID) throws {
      try state.withLock { store in
        store.sessionApprovals.removeAll { $0.profileID == profileID }
        let hadPersisted = store.persistedApprovals.contains { $0.profileID == profileID }
        guard hadPersisted else {
          // No-op when uninitialized or when this profile has no persisted approvals.
          return
        }
        let updated = store.persistedApprovals.filter { $0.profileID != profileID }
        try persistApprovalsLocked(&store, updatedApprovals: updated, isRevocation: true)
      }
    }

    public func revokeAllApprovals() throws {
      try state.withLock { store in
        store.sessionApprovals.removeAll()
        guard !store.persistedApprovals.isEmpty || store.currentGeneration > 0 else {
          return
        }
        try persistApprovalsLocked(&store, updatedApprovals: [], isRevocation: true)
      }
    }

    /// Revokes all persisted and in-memory approvals for a profile whose AI agent control has been
    /// disabled, ensuring disabled profile UUIDs do not linger in `approvals.json`.
    public func disableProfile(_ profileID: UUID) throws {
      try revokeAllApprovals(for: profileID)
    }

    /// Removes all approvals and activity log records belonging to a deleted profile.
    /// Always runs `removeActivity(for:)` even if revoking approvals throws.
    public func removeProfile(_ profileID: UUID) throws {
      var firstError: Error?
      do {
        try revokeAllApprovals(for: profileID)
      } catch {
        firstError = error
      }
      do {
        try removeActivity(for: profileID)
      } catch {
        if firstError == nil {
          firstError = error
        }
      }
      if let firstError {
        throw firstError
      }
    }

    // MARK: - Local Rotating JSONL Activity Log

    /// Appends one `AgentActivityRecord` line to `activity.jsonl`, rotating to
    /// `activity.1.jsonl` once the file would exceed `maxActivityFileBytes` (default 2 MiB).
    ///
    /// Security and privacy invariants:
    /// - Enforces strict host-only sanitization on `record.originHost` so credentials, paths,
    ///   queries, and fragments never reach disk even if a caller passes a full URL.
    /// - Never logs a disabled profile's `profileID` or `.profileDisabled`: any record carrying
    ///   `.profileDisabled` is redacted to `.profileNotFound` with `profileID = nil`.
    /// - Prepends `\n` when the existing file does not end with `0x0A` so a prior crash-truncated
    ///   fragment never merges with the newly appended JSONL record.
    public func appendActivity(_ record: AgentActivityRecord) throws {
      let sanitizedRecord = Self.sanitizeActivityRecordForStorage(record)
      let lineData = try Self.encodeActivityLine(sanitizedRecord)
      try state.withLock { _ in
        let dirFD = try ensureHardenedDirectory()
        defer { Darwin.close(dirFD) }

        var fd = try openActivityForAppend(in: dirFD)
        var closeFD = true
        defer {
          if closeFD {
            Darwin.close(fd)
          }
        }

        var fileStat = stat()
        guard fstat(fd, &fileStat) == 0 else {
          throw AgentControlStoreError.fileOperationFailed(errno: errno)
        }
        guard (fileStat.st_mode & S_IFMT) == S_IFREG,
          fileStat.st_nlink == 1,
          fileStat.st_uid == geteuid()
        else {
          throw AgentControlStoreError.invalidFileMetadata
        }
        guard fchmod(fd, 0o600) == 0 else {
          throw AgentControlStoreError.fileOperationFailed(errno: errno)
        }

        var bytesToWrite = lineData
        var needsLeadingNewline = false
        if fileStat.st_size > 0 {
          var trailingByte: UInt8 = 0x0A
          let readCount = Darwin.pread(fd, &trailingByte, 1, fileStat.st_size - 1)
          if readCount == 1 && trailingByte != 0x0A {
            needsLeadingNewline = true
          }
        }

        let projectedAddition = lineData.count + (needsLeadingNewline ? 1 : 0)
        if fileStat.st_size > 0
          && Int64(fileStat.st_size) + Int64(projectedAddition) > Int64(maxActivityFileBytes)
        {
          Darwin.close(fd)
          closeFD = false

          try refuseIfSymlink(in: dirFD, name: Self.rotatedActivityFilename)
          guard
            Darwin.renameat(dirFD, Self.activityFilename, dirFD, Self.rotatedActivityFilename) == 0
          else {
            throw AgentControlStoreError.fileOperationFailed(errno: errno)
          }
          _ = fsync(dirFD)

          fd = try openActivityForAppend(in: dirFD)
          closeFD = true

          var rotatedStat = stat()
          guard fstat(fd, &rotatedStat) == 0,
            (rotatedStat.st_mode & S_IFMT) == S_IFREG,
            rotatedStat.st_nlink == 1,
            rotatedStat.st_uid == geteuid(),
            fchmod(fd, 0o600) == 0
          else {
            throw AgentControlStoreError.invalidFileMetadata
          }
          needsLeadingNewline = false
        }

        if needsLeadingNewline {
          var prefixed = Data(capacity: 1 + lineData.count)
          prefixed.append(0x0A)
          prefixed.append(lineData)
          bytesToWrite = prefixed
        }

        try Self.writeAll(bytesToWrite, to: fd)
      }
    }

    /// Reads chronological activity records across `activity.1.jsonl` and `activity.jsonl`,
    /// safely discarding any truncated trailing line left by a crash.
    public func readActivity(
      profileID: UUID? = nil,
      limit: Int? = nil
    ) throws -> [AgentActivityRecord] {
      try state.withLock { _ in
        guard let dirFD = try openExistingHardenedDirectoryIfPresent() else {
          return []
        }
        defer { Darwin.close(dirFD) }

        var records: [AgentActivityRecord] = []
        for filename in [Self.rotatedActivityFilename, Self.activityFilename] {
          if let data = try readRegularFileNoFollow(
            in: dirFD,
            name: filename,
            maxBytes: Self.maxActivityReadBytes,
            enforceOwnerOnlyPermissions: false
          ) {
            records.append(contentsOf: Self.parseActivityLines(data))
          }
        }

        if let profileID {
          records = records.filter { $0.profileID == profileID }
        }
        if let limit {
          guard limit > 0 else { return [] }
          if records.count > limit {
            records = Array(records.suffix(limit))
          }
        }
        return records
      }
    }

    /// Atomically filters out all activity entries belonging to `profileID` from both
    /// `activity.1.jsonl` and `activity.jsonl`.
    public func removeActivity(for profileID: UUID) throws {
      try state.withLock { _ in
        guard let dirFD = try openExistingHardenedDirectoryIfPresent() else { return }
        defer { Darwin.close(dirFD) }

        for filename in [Self.rotatedActivityFilename, Self.activityFilename] {
          guard
            let existing = try readRegularFileNoFollow(
              in: dirFD,
              name: filename,
              maxBytes: Self.maxActivityReadBytes,
              enforceOwnerOnlyPermissions: false
            )
          else {
            continue
          }

          let kept = Self.parseActivityLines(existing).filter { $0.profileID != profileID }
          var output = Data()
          for record in kept {
            output.append(try Self.encodeActivityLine(record))
          }
          try atomicReplaceRegularFile(in: dirFD, name: filename, data: output)
        }
      }
    }

    /// Removes both activity log files safely inside the verified directory.
    public func clearActivity() throws {
      try state.withLock { _ in
        guard let dirFD = try openExistingHardenedDirectoryIfPresent() else { return }
        defer { Darwin.close(dirFD) }

        for filename in [Self.activityFilename, Self.rotatedActivityFilename] {
          try refuseIfSymlink(in: dirFD, name: filename)
          if Darwin.unlinkat(dirFD, filename, 0) != 0 && errno != ENOENT {
            throw AgentControlStoreError.fileOperationFailed(errno: errno)
          }
        }
        _ = fsync(dirFD)
      }
    }

    /// Extracts only `host[:port]` via `AgentActivityRecord.sanitizedOriginHost(from:)` so
    /// paths, query strings, fragments, and credentials never enter the activity log.
    public static func sanitizeOriginHostForActivityLog(_ rawURL: String?) -> String? {
      AgentActivityRecord.sanitizedOriginHost(from: rawURL)
    }

    /// Computes lowercase SHA-256 hex digest of raw bytes.
    public static func sha256Hex(_ data: Data) -> String {
      let digest = SHA256.hash(data: data)
      return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Private Persistence Helpers

    private func persistApprovalsLocked(
      _ store: inout StoreState,
      updatedApprovals: [AgentPersistentApproval],
      isRevocation: Bool
    ) throws {
      let dirFD = try ensureHardenedDirectory()
      defer { Darwin.close(dirFD) }

      try refuseIfSymlink(in: dirFD, name: Self.approvalsFilename)

      let key: Data
      let existingAnchor: AgentIntegrityAnchor?
      do {
        key = try keyProvider.loadOrCreateKey(createIfMissing: true)
        existingAnchor = try keyProvider.loadAnchor()
      } catch {
        throw AgentControlStoreError.integrityProviderFailed(String(describing: error))
      }

      let committedGen = existingAnchor?.generation ?? 0
      let committedDigest = existingAnchor?.digestHex ?? ""
      let maxKnown = max(
        store.currentGeneration,
        max(committedGen, existingAnchor?.pendingGeneration ?? 0)
      )
      let (nextGeneration, overflow) = maxKnown.addingReportingOverflow(1)
      guard !overflow else {
        throw AgentControlStoreError.integrityProviderFailed("Approval generation counter overflow")
      }

      let payload = ApprovalsPayload(approvals: updatedApprovals)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]

      let payloadBytes: Data
      do {
        payloadBytes = try encoder.encode(payload)
      } catch {
        throw AgentControlStoreError.encodingFailed
      }

      let macInput = Self.makeMACInput(
        version: Self.envelopeVersion,
        generation: nextGeneration,
        payloadBytes: payloadBytes
      )
      let mac = HMAC<SHA256>.authenticationCode(
        for: macInput, using: SymmetricKey(data: key))
      let envelope = ApprovalsEnvelope(
        version: Self.envelopeVersion,
        generation: nextGeneration,
        payloadBase64: payloadBytes.base64EncodedString(),
        hmacHex: Self.hexEncode(Data(mac))
      )

      let envelopeBytes: Data
      do {
        envelopeBytes = try encoder.encode(envelope)
      } catch {
        throw AgentControlStoreError.encodingFailed
      }
      let nextDigestHex = Self.sha256Hex(envelopeBytes)

      // 1. Write and F_FULLFSYNC the temp file BEFORE touching Keychain.
      let tempName = try stageTempRegularFile(
        in: dirFD, name: Self.approvalsFilename, data: envelopeBytes)
      var unlinkTemp = true
      defer {
        if unlinkTemp {
          _ = Darwin.unlinkat(dirFD, tempName, 0)
        }
      }

      // 2. Update Keychain anchor before renameat().
      // For revocations/downgrades, advance directly to (nextGeneration, nextDigestHex) with NO
      // fallback to the old pre-revocation digest so a crash fails closed and can never resurrect
      // a revoked grant.
      if isRevocation {
        let revokedAnchor = AgentIntegrityAnchor(
          generation: nextGeneration,
          digestHex: nextDigestHex
        )
        do {
          try keyProvider.saveAnchor(revokedAnchor)
        } catch {
          throw AgentControlStoreError.integrityProviderFailed(String(describing: error))
        }
      } else {
        let preparedAnchor = AgentIntegrityAnchor(
          generation: committedGen,
          digestHex: committedDigest,
          pendingGeneration: nextGeneration,
          pendingDigestHex: nextDigestHex
        )
        do {
          try keyProvider.saveAnchor(preparedAnchor)
        } catch {
          throw AgentControlStoreError.integrityProviderFailed(String(describing: error))
        }
      }

      // 3. Atomically publish staged approvals.json.
      guard Darwin.renameat(dirFD, tempName, dirFD, Self.approvalsFilename) == 0 else {
        let code = errno
        if isRevocation {
          // The direct Keychain anchor already advanced to nextGeneration without fallback;
          // fail closed in memory immediately so revoked or downgraded grants cannot linger.
          store.persistedApprovals = updatedApprovals
          store.currentGeneration = nextGeneration
          store.storageWarning =
            "Saved AI control approvals could not be updated after revocation; revoked grants were cleared in memory."
        }
        throw AgentControlStoreError.fileOperationFailed(errno: code)
      }
      unlinkTemp = false
      _ = fsync(dirFD)

      // 4. Immediately synchronize in-memory state once renameat() succeeds (even if Phase 2 throws).
      store.persistedApprovals = updatedApprovals
      store.currentGeneration = nextGeneration
      store.storageWarning = nil

      // 5. Phase 2 (additive grants only): clear pending fields now that renameat() committed.
      if !isRevocation {
        let finalizedAnchor = AgentIntegrityAnchor(
          generation: nextGeneration,
          digestHex: nextDigestHex
        )
        do {
          try keyProvider.saveAnchor(finalizedAnchor)
        } catch {
          throw AgentControlStoreError.integrityProviderFailed(String(describing: error))
        }
      }
    }

    private func ensureHardenedDirectory() throws -> Int32 {
      let path = directoryURL.path
      var linkStat = stat()
      if Darwin.lstat(path, &linkStat) == 0 && (linkStat.st_mode & S_IFMT) == S_IFLNK {
        throw AgentControlStoreError.symlinkRefused(path)
      }

      let parentURL = directoryURL.deletingLastPathComponent()
      if !parentURL.path.isEmpty && !FileManager.default.fileExists(atPath: parentURL.path) {
        do {
          try FileManager.default.createDirectory(
            at: parentURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
          )
        } catch {
          throw AgentControlStoreError.directoryOpenFailed(errno: EIO)
        }
      }

      if Darwin.mkdir(path, 0o700) != 0 && errno != EEXIST {
        throw AgentControlStoreError.directoryOpenFailed(errno: errno)
      }
      return try openHardenedDirectoryFD(at: path)
    }

    private func openExistingHardenedDirectoryIfPresent() throws -> Int32? {
      let path = directoryURL.path
      var linkStat = stat()
      if Darwin.lstat(path, &linkStat) != 0 {
        if errno == ENOENT { return nil }
        throw AgentControlStoreError.directoryOpenFailed(errno: errno)
      }
      if (linkStat.st_mode & S_IFMT) == S_IFLNK {
        throw AgentControlStoreError.symlinkRefused(path)
      }
      return try openHardenedDirectoryFD(at: path)
    }

    private func openHardenedDirectoryFD(at path: String) throws -> Int32 {
      let dirFD = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard dirFD >= 0 else {
        let code = errno
        // On Darwin, open(..., O_DIRECTORY | O_NOFOLLOW) on a symlink returns ENOTDIR (20)
        // as well as ELOOP (62); treat both as symlink/non-directory rejection.
        if code == ELOOP || code == ENOTDIR {
          throw AgentControlStoreError.symlinkRefused(path)
        }
        throw AgentControlStoreError.directoryOpenFailed(errno: code)
      }

      var dirStat = stat()
      guard fstat(dirFD, &dirStat) == 0 else {
        let code = errno
        Darwin.close(dirFD)
        throw AgentControlStoreError.directoryOpenFailed(errno: code)
      }
      guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
        Darwin.close(dirFD)
        throw AgentControlStoreError.invalidFileMetadata
      }
      let expectedUID = geteuid()
      guard dirStat.st_uid == expectedUID else {
        Darwin.close(dirFD)
        throw AgentControlStoreError.directoryOwnershipMismatch(
          expected: expectedUID, actual: dirStat.st_uid)
      }
      guard fchmod(dirFD, 0o700) == 0 else {
        let code = errno
        Darwin.close(dirFD)
        throw AgentControlStoreError.directoryOpenFailed(errno: code)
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
        throw AgentControlStoreError.directoryOpenFailed(errno: getPathErrno)
      }
      let nulIndex = pathBuffer.firstIndex(of: 0) ?? pathBuffer.count
      let canonicalPath = String(decoding: pathBuffer[..<nulIndex], as: UTF8.self)
      let parentPath = directoryURL.deletingLastPathComponent().standardizedFileURL.path
      guard let resolvedParentC = Darwin.realpath(parentPath, nil) else {
        let code = errno
        Darwin.close(dirFD)
        throw AgentControlStoreError.directoryOpenFailed(errno: code)
      }
      defer { Darwin.free(resolvedParentC) }
      let resolvedParent = String(cString: resolvedParentC)
      let leaf = directoryURL.lastPathComponent
      let rawExpected: String
      if leaf.isEmpty || leaf == "/" {
        rawExpected = resolvedParent
      } else if resolvedParent == "/" {
        rawExpected = "/" + leaf
      } else {
        rawExpected = resolvedParent + "/" + leaf
      }
      let expectedCanonical =
        rawExpected.count > 1 && rawExpected.hasSuffix("/")
        ? String(rawExpected.dropLast())
        : rawExpected
      guard canonicalPath == expectedCanonical else {
        Darwin.close(dirFD)
        throw AgentControlStoreError.symlinkRefused(path)
      }

      return dirFD
    }

    private func refuseIfSymlink(in dirFD: Int32, name: String) throws {
      var st = stat()
      if fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 {
        if (st.st_mode & S_IFMT) == S_IFLNK {
          throw AgentControlStoreError.symlinkRefused(name)
        }
        if (st.st_mode & S_IFMT) != S_IFREG || st.st_nlink != 1 || st.st_uid != geteuid() {
          throw AgentControlStoreError.invalidFileMetadata
        }
      } else if errno != ENOENT {
        throw AgentControlStoreError.fileOperationFailed(errno: errno)
      }
    }

    private func readRegularFileNoFollow(
      in dirFD: Int32,
      name: String,
      maxBytes: Int,
      enforceOwnerOnlyPermissions: Bool
    ) throws -> Data? {
      let fd = Darwin.openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
      if fd < 0 {
        let code = errno
        if code == ENOENT { return nil }
        if code == ELOOP {
          throw AgentControlStoreError.symlinkRefused(name)
        }
        throw AgentControlStoreError.fileOperationFailed(errno: code)
      }
      defer { Darwin.close(fd) }

      var fileStat = stat()
      guard fstat(fd, &fileStat) == 0 else {
        throw AgentControlStoreError.fileOperationFailed(errno: errno)
      }
      guard (fileStat.st_mode & S_IFMT) == S_IFREG,
        fileStat.st_nlink == 1,
        fileStat.st_uid == geteuid()
      else {
        throw AgentControlStoreError.invalidFileMetadata
      }
      if enforceOwnerOnlyPermissions {
        guard fchmod(fd, 0o600) == 0 else {
          throw AgentControlStoreError.fileOperationFailed(errno: errno)
        }
      }
      guard fileStat.st_size <= Int64(maxBytes) else {
        throw AgentControlStoreError.invalidFileMetadata
      }

      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 16 * 1024)
      while true {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count > 0 {
          if data.count + count > maxBytes {
            throw AgentControlStoreError.invalidFileMetadata
          }
          data.append(buffer, count: count)
        } else if count == 0 {
          break
        } else if errno == EINTR {
          continue
        } else {
          throw AgentControlStoreError.fileOperationFailed(errno: errno)
        }
      }
      return data
    }

    private func openActivityForAppend(in dirFD: Int32) throws -> Int32 {
      let fd = Darwin.openat(
        dirFD,
        Self.activityFilename,
        O_RDWR | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
        0o600
      )
      guard fd >= 0 else {
        let code = errno
        if code == ELOOP {
          throw AgentControlStoreError.symlinkRefused(Self.activityFilename)
        }
        if code == ENXIO {
          throw AgentControlStoreError.invalidFileMetadata
        }
        throw AgentControlStoreError.fileOperationFailed(errno: code)
      }
      return fd
    }

    private func stageTempRegularFile(in dirFD: Int32, name: String, data: Data) throws -> String {
      try refuseIfSymlink(in: dirFD, name: name)

      var openedFD: Int32 = -1
      var chosenTempName = ""
      var lastErrno: Int32 = EEXIST
      for _ in 0..<16 {
        let candidate = ".\(name).\(UUID().uuidString).tmp"
        let fd = Darwin.openat(
          dirFD,
          candidate,
          O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
          0o600
        )
        if fd >= 0 {
          openedFD = fd
          chosenTempName = candidate
          break
        }
        lastErrno = errno
        if lastErrno != EEXIST {
          throw AgentControlStoreError.fileOperationFailed(errno: lastErrno)
        }
      }
      guard openedFD >= 0 else {
        throw AgentControlStoreError.fileOperationFailed(errno: lastErrno)
      }

      var closeTempFD = true
      var unlinkTemp = true
      defer {
        if closeTempFD { Darwin.close(openedFD) }
        if unlinkTemp { _ = Darwin.unlinkat(dirFD, chosenTempName, 0) }
      }

      guard fchmod(openedFD, 0o600) == 0 else {
        throw AgentControlStoreError.fileOperationFailed(errno: errno)
      }
      try Self.writeAll(data, to: openedFD)
      if fcntl(openedFD, F_FULLFSYNC) != 0 {
        guard fsync(openedFD) == 0 else {
          throw AgentControlStoreError.fileOperationFailed(errno: errno)
        }
      }
      Darwin.close(openedFD)
      closeTempFD = false
      unlinkTemp = false
      return chosenTempName
    }

    private func atomicReplaceRegularFile(in dirFD: Int32, name: String, data: Data) throws {
      let tempName = try stageTempRegularFile(in: dirFD, name: name, data: data)
      var unlinkTemp = true
      defer {
        if unlinkTemp {
          _ = Darwin.unlinkat(dirFD, tempName, 0)
        }
      }

      guard Darwin.renameat(dirFD, tempName, dirFD, name) == 0 else {
        throw AgentControlStoreError.fileOperationFailed(errno: errno)
      }
      unlinkTemp = false
      _ = fsync(dirFD)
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
            throw AgentControlStoreError.fileOperationFailed(errno: code)
          }
          guard written > 0 else {
            throw AgentControlStoreError.fileOperationFailed(errno: EIO)
          }
          offset += written
        }
      }
    }

    private static func sanitizeActivityRecordForStorage(
      _ record: AgentActivityRecord
    ) -> AgentActivityRecord {
      let sanitizedHost: String?
      if let rawHost = record.originHost?.trimmingCharacters(in: .whitespacesAndNewlines),
        !rawHost.isEmpty
      {
        if rawHost.contains("://") {
          sanitizedHost = AgentActivityRecord.sanitizedOriginHost(from: rawHost)
        } else {
          sanitizedHost = AgentActivityRecord.sanitizedOriginHost(from: "https://\(rawHost)")
        }
      } else {
        sanitizedHost = nil
      }

      // Privacy invariant: never log a disabled profile's UUID or `.profileDisabled`.
      let sanitizedProfileID: UUID?
      let sanitizedErrorCode: AgentErrorCode?
      if record.errorCode == .profileDisabled {
        sanitizedProfileID = nil
        sanitizedErrorCode = .profileNotFound
      } else {
        sanitizedProfileID = record.profileID
        sanitizedErrorCode = record.errorCode
      }

      return AgentActivityRecord(
        id: record.id,
        timestamp: record.timestamp,
        agentID: record.agentID,
        agentDisplayName: record.agentDisplayName,
        profileID: sanitizedProfileID,
        action: record.action,
        originHost: sanitizedHost,
        outcome: record.outcome,
        errorCode: sanitizedErrorCode,
        durationMs: record.durationMs
      )
    }

    private static func encodeActivityLine(_ record: AgentActivityRecord) throws -> Data {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      var data: Data
      do {
        data = try encoder.encode(record)
      } catch {
        throw AgentControlStoreError.encodingFailed
      }
      data.append(0x0A)
      return data
    }

    private static func parseActivityLines(_ data: Data) -> [AgentActivityRecord] {
      guard !data.isEmpty else { return [] }
      let endsWithNewline = data.last == 0x0A
      var rawLines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
      if !endsWithNewline, !rawLines.isEmpty {
        // Discard truncated trailing line that was never newline-terminated.
        rawLines.removeLast()
      }

      let decoder = JSONDecoder()
      var records: [AgentActivityRecord] = []
      for (index, rawLine) in rawLines.enumerated() {
        if rawLine.isEmpty { continue }
        let lineData = Data(rawLine)
        guard
          validateJSONNestingDepth(lineData, maxDepth: AgentProtocolConstants.maxNestingDepth)
        else {
          if index == rawLines.count - 1 {
            break
          }
          continue
        }
        do {
          let record = try decoder.decode(AgentActivityRecord.self, from: lineData)
          records.append(record)
        } catch {
          // If the final non-empty line is truncated/corrupted JSON, discard it cleanly.
          if index == rawLines.count - 1 {
            break
          }
        }
      }
      return records
    }

    private static func makeMACInput(
      version: Int,
      generation: UInt64,
      payloadBytes: Data
    ) -> Data {
      var input = macDomainTag
      var beVersion = UInt32(version).bigEndian
      withUnsafeBytes(of: &beVersion) { input.append(contentsOf: $0) }
      var beGeneration = generation.bigEndian
      withUnsafeBytes(of: &beGeneration) { input.append(contentsOf: $0) }
      input.append(payloadBytes)
      return input
    }

    private static func hexEncode(_ data: Data) -> String {
      data.map { String(format: "%02x", $0) }.joined()
    }

    private static func hexDecode(_ hex: String) -> Data? {
      let chars = Array(hex.utf8)
      guard chars.count % 2 == 0 else { return nil }
      var result = Data(capacity: chars.count / 2)
      var index = 0
      while index < chars.count {
        guard let hi = hexNibble(chars[index]), let lo = hexNibble(chars[index + 1]) else {
          return nil
        }
        result.append((hi << 4) | lo)
        index += 2
      }
      return result
    }

    private static func hexNibble(_ ascii: UInt8) -> UInt8? {
      switch ascii {
      case 0x30...0x39: return ascii - 0x30
      case 0x41...0x46: return ascii - 0x41 + 10
      case 0x61...0x66: return ascii - 0x61 + 10
      default: return nil
      }
    }
  }

  private struct ApprovalsPayload: Codable, Sendable {
    let approvals: [AgentPersistentApproval]
  }

  private struct ApprovalsEnvelope: Codable, Sendable {
    let version: Int
    let generation: UInt64
    let payloadBase64: String
    let hmacHex: String
  }
#endif
