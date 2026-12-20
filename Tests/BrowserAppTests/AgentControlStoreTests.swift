// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Synchronization
  import Testing

  @testable import ArcusisBrowser

  @Suite
  struct AgentControlStoreTests {
    private static let verifiedPeerKey = AgentPeerKey.verifiedCode(
      teamID: "ABCD123456",
      signingID: "com.example.desktop-client",
      requirementHashHex: String(repeating: "c", count: 64)
    )
    private static let sharedCLIBucketKey = AgentPeerKey.pairedGrant(
      grantID: AgentPeerVerifier.sharedCLIBucketID)

    /// Configurable spy provider to verify anchor write order and Phase 2 failure behavior.
    private final class SpyIntegrityKeyProvider: AgentIntegrityKeyProvider, Sendable {
      private struct State {
        var key: Data?
        var anchor: AgentIntegrityAnchor?
        var savedAnchors: [AgentIntegrityAnchor] = []
        var failSaveAnchorAfterCount: Int?
        var saveCount = 0
        var onSaveAnchor: (@Sendable (AgentIntegrityAnchor) -> Void)?
      }

      private let state: Mutex<State>

      init(
        initialKey: Data? = Data(repeating: 0x42, count: 32),
        initialAnchor: AgentIntegrityAnchor? = nil
      ) {
        self.state = Mutex(State(key: initialKey, anchor: initialAnchor))
      }

      var savedAnchors: [AgentIntegrityAnchor] {
        state.withLock { $0.savedAnchors }
      }

      func setFailSaveAnchorAfterCount(_ limit: Int?) {
        state.withLock { $0.failSaveAnchorAfterCount = limit }
      }

      func setOnSaveAnchor(_ callback: (@Sendable (AgentIntegrityAnchor) -> Void)?) {
        state.withLock { $0.onSaveAnchor = callback }
      }

      func loadOrCreateKey(createIfMissing: Bool) throws -> Data {
        try state.withLock { s in
          if let existing = s.key { return existing }
          guard createIfMissing else { throw AgentIntegrityKeyError.keyNotFound }
          let generated = Data(repeating: 0x55, count: 32)
          s.key = generated
          return generated
        }
      }

      func loadAnchor() throws -> AgentIntegrityAnchor? {
        state.withLock { $0.anchor }
      }

      func saveAnchor(_ anchor: AgentIntegrityAnchor) throws {
        let callback = try state.withLock { s -> (@Sendable (AgentIntegrityAnchor) -> Void)? in
          s.saveCount += 1
          if let limit = s.failSaveAnchorAfterCount, s.saveCount > limit {
            throw AgentIntegrityKeyError.keychainFailure(errSecAuthFailed)
          }
          s.anchor = anchor
          s.savedAnchors.append(anchor)
          return s.onSaveAnchor
        }
        callback?(anchor)
      }
    }

    @Test func persistentApprovalsRoundTripWithOwnerOnlyPermissionsAndRejectEphemeralAlwaysKeys()
      throws
    {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let provider = InMemoryAgentIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: provider)
      let profileID = UUID()

      // Arbitrary ephemeral unverified pairedGrant keys cannot persist as `.always`.
      let ephemeralAlways = AgentPersistentApproval(
        peerKey: .pairedGrant(grantID: UUID()),
        profileID: profileID,
        level: .read,
        displayName: "Unsigned Tool",
        lifetime: .always
      )
      #expect(throws: AgentControlStoreError.peerNotEligibleForPersistentApproval) {
        try store.grantApproval(ephemeralAlways)
      }

      let grant = AgentPersistentApproval(
        peerKey: Self.verifiedPeerKey,
        profileID: profileID,
        level: .read,
        displayName: "Example Client",
        lifetime: .always
      )
      try store.grantApproval(grant)

      let approvalsURL = directory.appendingPathComponent(AgentControlStore.approvalsFilename)
      #expect(try posixPermissions(of: directory.path) == 0o700)
      #expect(try posixPermissions(of: approvalsURL.path) == 0o600)
      #expect(
        !FileManager.default.fileExists(
          atPath: approvalsURL.appendingPathExtension("backup").path))

      let reloaded = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(reloaded.storageWarning == nil)
      #expect(reloaded.approvals().count == 1)
      #expect(reloaded.approval(for: Self.verifiedPeerKey, profileID: profileID)?.level == .read)
      #expect(
        reloaded.approval(for: Self.verifiedPeerKey, profileID: profileID)?.lifetime == .always)
      #expect(reloaded.currentGeneration == 1)
      let anchor = try #require(try provider.loadAnchor())
      #expect(anchor.generation == 1)
      #expect(anchor.pendingGeneration == nil)
      #expect(anchor.pendingDigestHex == nil)
    }

    @Test func approvalLifetimeUntilQuitVsAlwaysAndSetLifetimeSyncsMemoryAndDisk() throws {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let provider = InMemoryAgentIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: provider)
      let profileID = UUID()
      let approvalsURL = directory.appendingPathComponent(AgentControlStore.approvalsFilename)

      // 1. `.untilQuit` shared CLI grant is stored strictly in memory (never written to disk).
      let cliSessionGrant = AgentPersistentApproval(
        peerKey: Self.sharedCLIBucketKey,
        profileID: profileID,
        level: .ask,
        displayName: "Shaar CLI",
        lifetime: .untilQuit
      )
      try store.grantApproval(cliSessionGrant)
      #expect(
        store.approval(for: Self.sharedCLIBucketKey, profileID: profileID)?.lifetime == .untilQuit)
      #expect(store.sessionApprovals().count == 1)
      #expect(store.persistedApprovals().isEmpty)
      #expect(!FileManager.default.fileExists(atPath: approvalsURL.path))
      #expect(try provider.loadAnchor() == nil)

      // Recreating store simulates quitting Shaar -> `.untilQuit` grant is gone.
      let afterQuit = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(afterQuit.approvals().isEmpty)
      #expect(afterQuit.storageWarning == nil)

      // 2. Ephemeral unverified peers can hold `.untilQuit` in memory, but cannot upgrade to `.always`.
      let ephemeralKey = AgentPeerKey.pairedGrant(grantID: UUID())
      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: ephemeralKey,
          profileID: profileID,
          level: .read,
          displayName: "python3",
          lifetime: .untilQuit
        )
      )
      #expect(store.approval(for: ephemeralKey, profileID: profileID)?.lifetime == .untilQuit)
      #expect(throws: AgentControlStoreError.peerNotEligibleForPersistentApproval) {
        try store.setLifetime(.always, peerKey: ephemeralKey, profileID: profileID)
      }

      // 3. Explicitly promoting shared CLI bucket via `setLifetime(.always, peerKey:profileID:)`
      //    persists to HMAC-signed `approvals.json` and survives reload.
      try store.setLifetime(.always, peerKey: Self.sharedCLIBucketKey, profileID: profileID)
      #expect(store.persistedApprovals().count == 1)
      #expect(
        store.approval(for: Self.sharedCLIBucketKey, profileID: profileID)?.lifetime == .always)
      #expect(FileManager.default.fileExists(atPath: approvalsURL.path))
      let persistedAlwaysBytes = try Data(contentsOf: approvalsURL)

      let reloadedAlways = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(reloadedAlways.storageWarning == nil)
      #expect(
        reloadedAlways.approval(for: Self.sharedCLIBucketKey, profileID: profileID)?.lifetime
          == .always)
      #expect(reloadedAlways.approval(for: ephemeralKey, profileID: profileID) == nil)

      // 4. Downgrading `.always` -> `.untilQuit` removes it from `approvals.json` using a direct
      //    anti-rollback anchor while keeping it active in memory until quit.
      try reloadedAlways.setLifetime(
        .untilQuit, for: AgentApprovalKey(peerKey: Self.sharedCLIBucketKey, profileID: profileID))
      #expect(reloadedAlways.persistedApprovals().isEmpty)
      #expect(reloadedAlways.sessionApprovals().count == 1)
      #expect(
        reloadedAlways.approval(for: Self.sharedCLIBucketKey, profileID: profileID)?.lifetime
          == .untilQuit)

      let afterDowngradeQuit = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(afterDowngradeQuit.storageWarning == nil)
      #expect(afterDowngradeQuit.approvals().isEmpty)

      // Replaying the prior `.always` file must fail closed.
      try persistedAlwaysBytes.write(to: approvalsURL)
      let replay = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(replay.approvals().isEmpty)
      #expect(replay.storageWarning != nil)
    }

    @Test func revocationAdvancesAnchorDirectlyWithNoFallbackAndStagesTempFileBeforeKeychain()
      throws
    {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let spy = SpyIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: spy)
      let profileID = UUID()
      let sawStagedTempBeforeFirstAnchor = Mutex(false)

      spy.setOnSaveAnchor { _ in
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        if entries.contains(where: { $0.hasPrefix(".approvals.json.") && $0.hasSuffix(".tmp") }) {
          sawStagedTempBeforeFirstAnchor.withLock { $0 = true }
        }
      }

      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.verifiedPeerKey,
          profileID: profileID,
          level: .full,
          displayName: "Example Client"
        )
      )
      #expect(sawStagedTempBeforeFirstAnchor.withLock { $0 })

      let approvalsURL = directory.appendingPathComponent(AgentControlStore.approvalsFilename)
      let gen1Bytes = try Data(contentsOf: approvalsURL)
      let anchorCountBeforeRevoke = spy.savedAnchors.count

      try store.revokeApproval(peerKey: Self.verifiedPeerKey, profileID: profileID)

      // Revocation must issue a SINGLE direct anchor save with NO pending fallback to gen 1.
      let revokeAnchors = Array(spy.savedAnchors.dropFirst(anchorCountBeforeRevoke))
      #expect(revokeAnchors.count == 1)
      let directAnchor = try #require(revokeAnchors.first)
      #expect(directAnchor.generation == 2)
      #expect(directAnchor.pendingGeneration == nil)
      #expect(directAnchor.pendingDigestHex == nil)

      // Simulate crash between direct anchor update and renameat() (disk still has gen 1):
      // reloadApprovals MUST fail closed rather than resurrecting the revoked grant.
      try gen1Bytes.write(to: approvalsURL)
      let crashedRevoke = AgentControlStore(directoryURL: directory, keyProvider: spy)
      #expect(crashedRevoke.approvals().isEmpty)
      #expect(crashedRevoke.storageWarning != nil)
    }

    @Test
    func revocationRenameFailureFailsClosedInMemoryAndMissingCommittedFileClearsSessionGrants()
      throws
    {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let spy = SpyIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: spy)
      let profileID = UUID()
      let approvalsURL = directory.appendingPathComponent(AgentControlStore.approvalsFilename)

      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.verifiedPeerKey,
          profileID: profileID,
          level: .full,
          displayName: "Example Client",
          lifetime: .always
        )
      )
      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.sharedCLIBucketKey,
          profileID: profileID,
          level: .read,
          displayName: "Shaar CLI",
          lifetime: .untilQuit
        )
      )

      // Make renameat() fail on the next revocation by swapping approvals.json with a directory
      // right after the direct revocation anchor is written to Keychain.
      spy.setOnSaveAnchor { _ in
        try? FileManager.default.removeItem(at: approvalsURL)
        try? FileManager.default.createDirectory(
          at: approvalsURL, withIntermediateDirectories: true)
      }

      do {
        try store.revokeApproval(peerKey: Self.verifiedPeerKey, profileID: profileID)
        Issue.record("Expected renameat failure to throw fileOperationFailed")
      } catch let error as AgentControlStoreError {
        if case .fileOperationFailed = error {
          // Expected.
        } else {
          Issue.record("Unexpected error: \(error)")
        }
      }

      // Even though renameat failed, in-memory state MUST have failed closed immediately.
      #expect(store.approval(for: Self.verifiedPeerKey, profileID: profileID) == nil)
      #expect(store.currentGeneration == 2)
      #expect(store.storageWarning != nil)

      // Clean up the injected directory so approvals.json is missing while committedGeneration > 0.
      spy.setOnSaveAnchor(nil)
      try FileManager.default.removeItem(at: approvalsURL)
      #expect(store.sessionApprovals().count == 1)

      // Reloading when a committed approvals file is missing must clear sessionApprovals too.
      store.reloadApprovals()
      #expect(store.approvals().isEmpty)
      #expect(store.sessionApprovals().isEmpty)
      #expect(store.storageWarning != nil)
    }

    @Test func phase2FailureKeepsMemorySyncedAndReloadFailsClosedWhenAnchorRecoveryFails() throws {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let spy = SpyIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: spy)
      let profileID = UUID()

      // Allow Phase 1 anchor save (save #1), fail Phase 2 anchor save (save #2).
      spy.setFailSaveAnchorAfterCount(1)
      do {
        try store.grantApproval(
          AgentPersistentApproval(
            peerKey: Self.verifiedPeerKey,
            profileID: profileID,
            level: .ask,
            displayName: "Example Client"
          )
        )
        Issue.record("Expected Phase 2 Keychain failure to throw")
      } catch let error as AgentControlStoreError {
        if case .integrityProviderFailed = error {
          // Expected.
        } else {
          Issue.record("Unexpected AgentControlStoreError: \(error)")
        }
      }

      // Even though Phase 2 threw, renameat() already committed so memory must reflect gen 1.
      #expect(store.approval(for: Self.verifiedPeerKey, profileID: profileID)?.level == .ask)
      #expect(store.currentGeneration == 1)

      // If reloadApprovals() also cannot finalize Phase 2 in Keychain, it MUST fail closed
      // (never silently swallow with try?).
      let failedRecovery = AgentControlStore(directoryURL: directory, keyProvider: spy)
      #expect(failedRecovery.approvals().isEmpty)
      #expect(failedRecovery.storageWarning != nil)

      // Once Keychain recovers, reloadApprovals() cleanly completes Phase 2.
      spy.setFailSaveAnchorAfterCount(nil)
      failedRecovery.reloadApprovals()
      #expect(failedRecovery.storageWarning == nil)
      #expect(
        failedRecovery.approval(for: Self.verifiedPeerKey, profileID: profileID)?.level == .ask)
    }

    @Test func hmacTamperFailsClosedWithZeroGrantsAndWarning() throws {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let provider = InMemoryAgentIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: provider)
      let profileID = UUID()

      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.verifiedPeerKey,
          profileID: profileID,
          level: .ask,
          displayName: "Example Client"
        )
      )

      let approvalsURL = directory.appendingPathComponent(AgentControlStore.approvalsFilename)
      var raw = try String(contentsOf: approvalsURL, encoding: .utf8)
      let marker = "\"hmacHex\":\""
      let range = try #require(raw.range(of: marker))
      let firstHexIndex = range.upperBound
      let replacement: Character = raw[firstHexIndex] == "0" ? "1" : "0"
      raw.replaceSubrange(firstHexIndex...firstHexIndex, with: String(replacement))
      try Data(raw.utf8).write(to: approvalsURL)

      let tampered = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(tampered.approvals().isEmpty)
      #expect(tampered.approval(for: Self.verifiedPeerKey, profileID: profileID) == nil)
      #expect(tampered.storageWarning != nil)
    }

    @Test func rollbackToEarlierGenerationAfterRevokeFailsClosed() throws {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let provider = InMemoryAgentIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: provider)
      let profileID = UUID()

      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.verifiedPeerKey,
          profileID: profileID,
          level: .full,
          displayName: "Example Client"
        )
      )
      #expect(store.currentGeneration == 1)

      let approvalsURL = directory.appendingPathComponent(AgentControlStore.approvalsFilename)
      let gen1Snapshot = try Data(contentsOf: approvalsURL)

      try store.revokeApproval(peerKey: Self.verifiedPeerKey, profileID: profileID)
      #expect(store.approvals().isEmpty)
      #expect(store.currentGeneration == 2)
      #expect(try provider.loadAnchor()?.generation == 2)

      // Attacker restores the validly signed gen-1 approvals file after gen-2 revocation.
      try gen1Snapshot.write(to: approvalsURL)

      let reloaded = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(reloaded.approvals().isEmpty)
      #expect(reloaded.approval(for: Self.verifiedPeerKey, profileID: profileID) == nil)
      #expect(reloaded.storageWarning != nil)
    }

    @Test func twoPhaseAnchorRecoversCrashBeforeAndAfterRenameWithoutWipingApprovals() throws {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let provider = InMemoryAgentIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: provider)
      let profileID = UUID()

      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.verifiedPeerKey,
          profileID: profileID,
          level: .read,
          displayName: "Example Client"
        )
      )
      let approvalsURL = directory.appendingPathComponent(AgentControlStore.approvalsFilename)
      let gen1Bytes = try Data(contentsOf: approvalsURL)
      let gen1Digest = AgentControlStore.sha256Hex(gen1Bytes)

      // 1. Simulate crash AFTER Phase 1 Keychain prepare but BEFORE renameat():
      //    disk still has gen 1 while Keychain records pending gen 2.
      try provider.saveAnchor(
        AgentIntegrityAnchor(
          generation: 1,
          digestHex: gen1Digest,
          pendingGeneration: 2,
          pendingDigestHex: String(repeating: "f", count: 64)
        )
      )
      let recoveredBeforeRename = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(recoveredBeforeRename.storageWarning == nil)
      #expect(recoveredBeforeRename.approvals().count == 1)
      #expect(
        recoveredBeforeRename.approval(for: Self.verifiedPeerKey, profileID: profileID)?.level
          == .read)
      #expect(try provider.loadAnchor()?.pendingGeneration == nil)

      // 2. Now commit gen 2 (.full), then simulate a crash AFTER renameat() and BEFORE Phase 2:
      //    disk already has gen 2 while Keychain still has (gen 1, pending gen 2).
      try recoveredBeforeRename.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.verifiedPeerKey,
          profileID: profileID,
          level: .full,
          displayName: "Example Client"
        )
      )
      let gen2Bytes = try Data(contentsOf: approvalsURL)
      let gen2Digest = AgentControlStore.sha256Hex(gen2Bytes)
      try provider.saveAnchor(
        AgentIntegrityAnchor(
          generation: 1,
          digestHex: gen1Digest,
          pendingGeneration: 2,
          pendingDigestHex: gen2Digest
        )
      )

      let recoveredAfterRename = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(recoveredAfterRename.storageWarning == nil)
      #expect(
        recoveredAfterRename.approval(for: Self.verifiedPeerKey, profileID: profileID)?.level
          == .full)
      #expect(recoveredAfterRename.currentGeneration == 2)
      let finalizedAnchor = try #require(try provider.loadAnchor())
      #expect(finalizedAnchor.generation == 2)
      #expect(finalizedAnchor.digestHex == gen2Digest)
      #expect(finalizedAnchor.pendingGeneration == nil)

      // Once Phase 2 finalized gen 2, replaying gen 1 must fail closed.
      try gen1Bytes.write(to: approvalsURL)
      let rolledBack = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(rolledBack.approvals().isEmpty)
      #expect(rolledBack.storageWarning != nil)
    }

    @Test func fifoPlantedAtApprovalsOrActivityFailsImmediatelyWithoutDeadlocking() throws {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let approvalsFIFO = directory.appendingPathComponent(AgentControlStore.approvalsFilename)
      #expect(Darwin.mkfifo(approvalsFIFO.path, 0o600) == 0)

      let provider = InMemoryAgentIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: provider)
      #expect(store.approvals().isEmpty)
      #expect(store.storageWarning != nil)

      let activityFIFO = directory.appendingPathComponent(AgentControlStore.activityFilename)
      #expect(Darwin.mkfifo(activityFIFO.path, 0o600) == 0)
      let record = AgentActivityRecord(
        agentID: "test",
        agentDisplayName: "Test",
        action: AgentMethod.open.rawValue,
        outcome: .allowed
      )
      #expect(throws: AgentControlStoreError.invalidFileMetadata) {
        try store.appendActivity(record)
      }
    }

    @Test
    func disableProfileRemovesApprovalsAndUninitializedRevokeIsNoOpAndRemoveProfileCleansActivity()
      throws
    {
      let baseDir = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let uninitDir = baseDir.appendingPathComponent("never-created")
      let uninitProvider = InMemoryAgentIntegrityKeyProvider()
      let uninitStore = AgentControlStore(directoryURL: uninitDir, keyProvider: uninitProvider)
      try uninitStore.revokeAllApprovals(for: UUID())
      #expect(!FileManager.default.fileExists(atPath: uninitDir.path))
      #expect(try uninitProvider.loadAnchor() == nil)

      let storeDir = baseDir.appendingPathComponent("active")
      let spy = SpyIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: storeDir, keyProvider: spy)
      let profileA = UUID()
      let profileB = UUID()

      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.verifiedPeerKey,
          profileID: profileA,
          level: .ask,
          displayName: "Example Client",
          lifetime: .always
        )
      )
      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.sharedCLIBucketKey,
          profileID: profileA,
          level: .read,
          displayName: "Shaar CLI",
          lifetime: .untilQuit
        )
      )
      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.verifiedPeerKey,
          profileID: profileB,
          level: .ask,
          displayName: "Example Client",
          lifetime: .always
        )
      )

      // disableProfile clears both persisted and session grants for profileA so its UUID does not
      // linger in approvals.json.
      try store.disableProfile(profileA)
      #expect(store.approvals(for: profileA).isEmpty)
      #expect(store.approvals(for: profileB).count == 1)
      let rawApprovals = try String(
        contentsOf: storeDir.appendingPathComponent(AgentControlStore.approvalsFilename),
        encoding: .utf8
      )
      #expect(!rawApprovals.contains(profileA.uuidString))

      // Even if revoking approvals for profileB fails (Keychain error), removeProfile MUST still
      // scrub profileB's activity records AND fail closed in memory for profileB's approvals.
      try store.appendActivity(
        AgentActivityRecord(
          agentID: "test",
          agentDisplayName: "Test",
          profileID: profileB,
          action: AgentMethod.tabs.rawValue,
          outcome: .allowed
        )
      )
      #expect(try store.readActivity(profileID: profileB).count == 1)
      spy.setFailSaveAnchorAfterCount(0)
      do {
        try store.removeProfile(profileB)
        Issue.record("Expected removeProfile to propagate revocation Keychain error")
      } catch {
        // Expected.
      }
      #expect(store.approvals(for: profileB).isEmpty)
      #expect(store.storageWarning != nil)
      #expect(try store.readActivity(profileID: profileB).isEmpty)
    }

    @Test func revocationFailsClosedInMemoryAndAdvancesKeychainAnchorEvenWhenLeafIsSymlink() throws
    {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let spy = SpyIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: spy)
      let profileID = UUID()
      let approvalsURL = directory.appendingPathComponent(AgentControlStore.approvalsFilename)

      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.verifiedPeerKey,
          profileID: profileID,
          level: .full,
          displayName: "Example Client",
          lifetime: .always
        )
      )
      let gen1Bytes = try Data(contentsOf: approvalsURL)
      #expect(try spy.loadAnchor()?.generation == 1)

      // Attacker swaps approvals.json with a symlink before user revokes the grant.
      let decoyURL = directory.appendingPathComponent("decoy.json")
      try Data("{}".utf8).write(to: decoyURL)
      try FileManager.default.removeItem(at: approvalsURL)
      try FileManager.default.createSymbolicLink(at: approvalsURL, withDestinationURL: decoyURL)

      #expect(throws: AgentControlStoreError.symlinkRefused(AgentControlStore.approvalsFilename)) {
        try store.revokeApproval(peerKey: Self.verifiedPeerKey, profileID: profileID)
      }

      // CRITICAL: Even though refuseIfSymlink threw, memory MUST immediately clear the revoked
      // grant, set storageWarning, AND advance the Keychain anchor so gen 1 can never be replayed.
      #expect(store.approval(for: Self.verifiedPeerKey, profileID: profileID) == nil)
      #expect(store.approvals().isEmpty)
      #expect(store.storageWarning != nil)
      #expect(try spy.loadAnchor()?.generation == 2)
      #expect(try spy.loadAnchor()?.pendingGeneration == nil)

      // Restoring the previously valid gen 1 file must fail closed on reload.
      try FileManager.default.removeItem(at: approvalsURL)
      try gen1Bytes.write(to: approvalsURL)
      let reloaded = AgentControlStore(directoryURL: directory, keyProvider: spy)
      #expect(reloaded.approvals().isEmpty)
      #expect(reloaded.storageWarning != nil)
    }

    @Test func phase2FailureNeverLeavesDuplicateSessionAndPersistedApprovals() throws {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let spy = SpyIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: directory, keyProvider: spy)
      let profileID = UUID()

      // Start with an in-memory `.untilQuit` grant for the shared CLI bucket.
      try store.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.sharedCLIBucketKey,
          profileID: profileID,
          level: .ask,
          displayName: "Shaar CLI",
          lifetime: .untilQuit
        )
      )
      #expect(store.sessionApprovals().count == 1)
      #expect(store.persistedApprovals().isEmpty)

      // Allow Phase 1 anchor save (save #1), fail Phase 2 anchor save (save #2).
      spy.setFailSaveAnchorAfterCount(1)
      do {
        try store.setLifetime(.always, peerKey: Self.sharedCLIBucketKey, profileID: profileID)
        Issue.record("Expected Phase 2 Keychain failure to throw")
      } catch let error as AgentControlStoreError {
        if case .integrityProviderFailed = error {
          // Expected.
        } else {
          Issue.record("Unexpected error: \(error)")
        }
      }

      // Disk committed `.always`, so memory must have EXACTLY one entry (in persistedApprovals)
      // and ZERO duplicate entries remaining in sessionApprovals.
      #expect(store.persistedApprovals().count == 1)
      #expect(store.sessionApprovals().isEmpty)
      #expect(store.approvals().count == 1)
      #expect(
        store.approval(for: Self.sharedCLIBucketKey, profileID: profileID)?.lifetime == .always)

      // Also verify grantApproval(.always) over an existing `.untilQuit` leaves no duplicates on Phase 2 failure.
      let directory2 = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory2) }
      let spy2 = SpyIntegrityKeyProvider()
      let store2 = AgentControlStore(directoryURL: directory2, keyProvider: spy2)
      let otherProfile = UUID()
      try store2.grantApproval(
        AgentPersistentApproval(
          peerKey: Self.verifiedPeerKey,
          profileID: otherProfile,
          level: .read,
          displayName: "Example Client",
          lifetime: .untilQuit
        )
      )
      spy2.setFailSaveAnchorAfterCount(1)
      do {
        try store2.grantApproval(
          AgentPersistentApproval(
            peerKey: Self.verifiedPeerKey,
            profileID: otherProfile,
            level: .ask,
            displayName: "Example Client",
            lifetime: .always
          )
        )
        Issue.record("Expected Phase 2 Keychain failure to throw")
      } catch is AgentControlStoreError {
        // Expected.
      }
      #expect(store2.sessionApprovals().isEmpty)
      #expect(store2.approvals(for: otherProfile).count == 1)
      #expect(store2.approval(for: Self.verifiedPeerKey, profileID: otherProfile)?.level == .ask)
    }

    @Test func ancestorSymlinkIsRefusedWithoutRealpathTautology() throws {
      let baseDir = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let attackerDir = baseDir.appendingPathComponent("attacker-target", isDirectory: true)
      try FileManager.default.createDirectory(
        at: attackerDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let symlinkedParent = baseDir.appendingPathComponent("Arcusis Browser")
      try FileManager.default.createSymbolicLink(
        at: symlinkedParent, withDestinationURL: attackerDir)

      let storeDir = symlinkedParent.appendingPathComponent("ai-control", isDirectory: true)
      let provider = InMemoryAgentIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: storeDir, keyProvider: provider)
      #expect(store.approvals().isEmpty)
      #expect(store.storageWarning != nil)

      do {
        try store.grantApproval(
          AgentPersistentApproval(
            peerKey: Self.verifiedPeerKey,
            profileID: UUID(),
            level: .read,
            displayName: "Example Client"
          )
        )
        Issue.record("Expected symlinkRefused for symlinked ancestor directory")
      } catch let error as AgentControlStoreError {
        if case .symlinkRefused = error {
          // Expected.
        } else {
          Issue.record("Unexpected error: \(error)")
        }
      }
      #expect(
        !FileManager.default.fileExists(
          atPath: attackerDir.appendingPathComponent("ai-control").path))
    }

    @Test func dotDotTraversalThroughSymlinkAncestorRefusesBeforeCreateDirectory() throws {
      let baseDir = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let victimRoot = baseDir.appendingPathComponent("victim-root", isDirectory: true)
      let victimSub = victimRoot.appendingPathComponent("sub", isDirectory: true)
      try FileManager.default.createDirectory(
        at: victimSub, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let evilSymlink = baseDir.appendingPathComponent("evil_symlink")
      try FileManager.default.createSymbolicLink(at: evilSymlink, withDestinationURL: victimSub)

      let traversedURL = URL(
        fileURLWithPath: "\(evilSymlink.path)/../escaped-store", isDirectory: true)
      let provider = InMemoryAgentIntegrityKeyProvider()
      let store = AgentControlStore(directoryURL: traversedURL, keyProvider: provider)

      do {
        try store.grantApproval(
          AgentPersistentApproval(
            peerKey: Self.verifiedPeerKey,
            profileID: UUID(),
            level: .read,
            displayName: "Example Client"
          )
        )
        Issue.record("Expected symlinkRefused for '..' traversal through symlink ancestor")
      } catch let error as AgentControlStoreError {
        if case .symlinkRefused = error {
          // Expected.
        } else {
          Issue.record("Unexpected error: \(error)")
        }
      }
      #expect(
        !FileManager.default.fileExists(
          atPath: victimRoot.appendingPathComponent("escaped-store").path))
    }

    @Test func keychainServiceNameIsScopedByChannelAndBundleIdentifier() {
      #expect(
        KeychainAgentIntegrityKeyProvider.serviceName(for: .stable)
          == "com.arcusis.browser.ai-control.integrity")
      #expect(
        KeychainAgentIntegrityKeyProvider.serviceName(for: .preview)
          == "com.arcusis.browser.engine-preview.ai-control.integrity")
      #expect(
        KeychainAgentIntegrityKeyProvider.serviceName(forBundleIdentifier: "com.arcusis.browser")
          == "com.arcusis.browser.ai-control.integrity")
      #expect(
        KeychainAgentIntegrityKeyProvider.serviceName(
          forBundleIdentifier: "com.arcusis.browser.engine-preview")
          == "com.arcusis.browser.engine-preview.ai-control.integrity")
      #expect(
        KeychainAgentIntegrityKeyProvider.defaultService
          == "com.arcusis.browser.ai-control.integrity")
      #expect(
        KeychainAgentIntegrityKeyProvider(channel: .preview).serviceName
          == "com.arcusis.browser.engine-preview.ai-control.integrity")
    }

    @Test func symlinkApprovalsFileAndSymlinkDirectoryAreRefused() throws {
      let baseDir = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: baseDir) }

      let provider = InMemoryAgentIntegrityKeyProvider()
      let storeDir = baseDir.appendingPathComponent("ai-control")
      try FileManager.default.createDirectory(
        at: storeDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

      let targetURL = baseDir.appendingPathComponent("outside.json")
      let targetContent = Data("{\"untouched\":true}".utf8)
      try targetContent.write(to: targetURL)

      let symlinkApprovals = storeDir.appendingPathComponent(AgentControlStore.approvalsFilename)
      try FileManager.default.createSymbolicLink(
        at: symlinkApprovals, withDestinationURL: targetURL)

      let loaded = AgentControlStore(directoryURL: storeDir, keyProvider: provider)
      #expect(loaded.approvals().isEmpty)
      #expect(loaded.storageWarning != nil)

      #expect(throws: AgentControlStoreError.symlinkRefused(AgentControlStore.approvalsFilename)) {
        try loaded.grantApproval(
          AgentPersistentApproval(
            peerKey: Self.verifiedPeerKey,
            profileID: UUID(),
            level: .read,
            displayName: "Example Client"
          )
        )
      }
      #expect(try Data(contentsOf: targetURL) == targetContent)

      let symlinkDir = baseDir.appendingPathComponent("link-dir")
      try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: storeDir)
      let symlinkStore = AgentControlStore(directoryURL: symlinkDir, keyProvider: provider)
      #expect(symlinkStore.approvals().isEmpty)
      #expect(symlinkStore.storageWarning != nil)
      #expect(throws: AgentControlStoreError.symlinkRefused(symlinkDir.path)) {
        try symlinkStore.grantApproval(
          AgentPersistentApproval(
            peerKey: Self.verifiedPeerKey,
            profileID: UUID(),
            level: .read,
            displayName: "Example Client"
          )
        )
      }
    }

    @Test func activityLogRotatesRecoversTruncationSanitizesHostsAndRedactsDisabledProfiles() throws
    {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let provider = InMemoryAgentIntegrityKeyProvider()
      let store = AgentControlStore(
        directoryURL: directory,
        keyProvider: provider,
        maxActivityFileBytes: 420
      )

      let profileA = UUID()
      let profileB = UUID()
      let disabledProfile = UUID()

      let sensitiveURL =
        "https://user:topsecret@app.example.com/oauth/callback?code=secret_code_123&token=bearer_xyz#frag"
      let originHost = try #require(
        AgentControlStore.sanitizeOriginHostForActivityLog(sensitiveURL))
      #expect(originHost == "app.example.com")

      // Pass raw unsanitized URL directly into appendActivity to verify store-level enforcement.
      for index in 0..<8 {
        let profile = index.isMultiple(of: 2) ? profileA : profileB
        let record = AgentActivityRecord(
          id: UUID(),
          timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
          agentID: "com.example.desktop-client",
          agentDisplayName: "Example Client",
          profileID: profile,
          action: AgentMethod.open.rawValue,
          originHost: sensitiveURL,
          outcome: .allowed,
          durationMs: 12 + index
        )
        try store.appendActivity(record)
      }

      // Disabled profile and private window errors must NEVER log profileID, originHost,
      // `.profileDisabled`, or `.privateWindowRefused`.
      let privateProfile = UUID()
      try store.appendActivity(
        AgentActivityRecord(
          agentID: "com.example.desktop-client",
          agentDisplayName: "Example Client",
          profileID: disabledProfile,
          action: AgentMethod.tabs.rawValue,
          originHost: "https://disabled.example.test/secret",
          outcome: .denied,
          errorCode: .profileDisabled
        )
      )
      try store.appendActivity(
        AgentActivityRecord(
          agentID: "com.example.desktop-client",
          agentDisplayName: "Example Client",
          profileID: privateProfile,
          action: AgentMethod.tabs.rawValue,
          originHost: "https://private-only.example.test/secret",
          outcome: .blocked,
          errorCode: .privateWindowRefused
        )
      )

      let activeURL = directory.appendingPathComponent(AgentControlStore.activityFilename)
      let rotatedURL = directory.appendingPathComponent(AgentControlStore.rotatedActivityFilename)
      #expect(FileManager.default.fileExists(atPath: activeURL.path))
      #expect(FileManager.default.fileExists(atPath: rotatedURL.path))
      #expect(try posixPermissions(of: activeURL.path) == 0o600)
      #expect(try posixPermissions(of: rotatedURL.path) == 0o600)

      let activeRaw = try String(contentsOf: activeURL, encoding: .utf8)
      let rotatedRaw = try String(contentsOf: rotatedURL, encoding: .utf8)
      for raw in [activeRaw, rotatedRaw] {
        #expect(!raw.contains("secret_code_123"))
        #expect(!raw.contains("bearer_xyz"))
        #expect(!raw.contains("topsecret"))
        #expect(!raw.contains("?code="))
        #expect(!raw.contains("/oauth/callback"))
        #expect(!raw.contains(disabledProfile.uuidString))
        #expect(!raw.contains(privateProfile.uuidString))
        #expect(!raw.contains("disabled.example.test"))
        #expect(!raw.contains("private-only.example.test"))
        #expect(!raw.contains(AgentErrorCode.profileDisabled.rawValue))
        #expect(!raw.contains(AgentErrorCode.privateWindowRefused.rawValue))
      }

      let beforeTruncation = try store.readActivity()
      #expect(beforeTruncation.count >= 2)
      #expect(beforeTruncation.last?.errorCode == .profileNotFound)
      #expect(beforeTruncation.last?.profileID == nil)
      #expect(beforeTruncation.last?.originHost == nil)

      // Append a crash-truncated trailing JSON fragment (no newline), then append a fresh record:
      // appendActivity must prepend '\n' so the new record is cleanly parsed instead of merged.
      let handle = try FileHandle(forWritingTo: activeURL)
      try handle.seekToEnd()
      try handle.write(contentsOf: Data("{\"id\":\"truncated-crash-line".utf8))
      try handle.close()

      let afterTruncation = try store.readActivity()
      #expect(afterTruncation == beforeTruncation)

      let postCrashRecord = AgentActivityRecord(
        agentID: "com.example.desktop-client",
        agentDisplayName: "Example Client",
        profileID: profileB,
        action: AgentMethod.status.rawValue,
        originHost: "safe.example.com",
        outcome: .allowed
      )
      try store.appendActivity(postCrashRecord)
      let afterAppend = try store.readActivity()
      #expect(afterAppend.contains(where: { $0.id == postCrashRecord.id }))

      // Filter out deleted profileA atomically across both rotated and active files.
      try store.removeActivity(for: profileA)
      let remaining = try store.readActivity()
      #expect(!remaining.isEmpty)
      #expect(remaining.allSatisfy { $0.profileID != profileA })

      try store.clearActivity()
      #expect(try store.readActivity().isEmpty)
    }

    @Test @MainActor func profileAIControlPreferenceDefaultsOffRemovesOnDeleteAndFailsClosed()
      throws
    {
      let directory = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let prefsURL = directory.appendingPathComponent("preferences.json")
      let profileID = UUID()
      let otherProfileID = UUID()

      let store = BrowserPreferencesStore(fileURL: prefsURL)
      #expect(!store.aiControlEnabled(for: profileID))
      #expect(!store.aiControlEnabled(for: otherProfileID))

      try store.persistAIControlEnabled(true, for: profileID)
      let reloaded = BrowserPreferencesStore(fileURL: prefsURL)
      #expect(reloaded.aiControlEnabled(for: profileID))
      #expect(!reloaded.aiControlEnabled(for: otherProfileID))

      try reloaded.removeProfile(profileID)
      let afterDelete = BrowserPreferencesStore(fileURL: prefsURL)
      #expect(!afterDelete.aiControlEnabled(for: profileID))

      let corruptURL = directory.appendingPathComponent("corrupt.json")
      try Data("{broken-json".utf8).write(to: corruptURL)
      let corruptStore = BrowserPreferencesStore(fileURL: corruptURL)
      #expect(corruptStore.storageNotice != nil)
      #expect(!corruptStore.aiControlEnabled(for: profileID))
      #expect(!corruptStore.setAIControlEnabled(true, for: profileID))
      #expect(!corruptStore.aiControlEnabled(for: profileID))
      #expect(throws: CocoaError.self) {
        try corruptStore.persistAIControlEnabled(true, for: profileID)
      }
    }

    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
      let rawURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("shaar-agent-store-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(
        at: rawURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      guard let resolved = Darwin.realpath(rawURL.path, nil) else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      defer { free(resolved) }
      return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    private func posixPermissions(of path: String) throws -> mode_t {
      var st = stat()
      guard Darwin.lstat(path, &st) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      return st.st_mode & 0o777
    }
  }
#endif
