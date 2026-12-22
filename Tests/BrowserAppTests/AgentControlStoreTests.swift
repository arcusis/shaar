// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol
  import Synchronization
  import Testing

  @testable import ArcusisBrowser

  /// Keeps the entry in memory and fails when a test asks for it.
  final class AgentTestVault: AgentControlVault {
    struct State {
      var data: Data?
      var readProblem: AgentControlProblem?
      var writeProblem: AgentControlProblem?
      var written: [Data] = []
      var afterRead: (@Sendable () -> Void)?
      var beforeLock: (@Sendable () -> Void)?
    }

    let keepsPermissions = true
    private let place = URL(
      fileURLWithPath: "/private/tmp/shaar-lock-\(UUID().uuidString.prefix(8))")
    let state = Mutex(State())

    init(_ data: Data? = nil) {
      state.withLock { $0.data = data }
    }

    deinit { try? FileManager.default.removeItem(at: place) }

    var data: Data? {
      get { state.withLock(\.data) }
      set { state.withLock { $0.data = newValue } }
    }
    var writes: Int { written.count }
    var written: [Data] { state.withLock(\.written) }

    /// The store asks for it when it needs the lock.
    var folder: URL {
      let action = state.withLock { state in
        defer { state.beforeLock = nil }
        return state.beforeLock
      }
      action?()
      return place
    }

    /// Runs once, when a change that has its turn asks for the lock.
    func beforeLock(_ action: @escaping @Sendable () -> Void) {
      state.withLock { $0.beforeLock = action }
    }

    /// Runs after the entry was read and before it is handed over.
    func afterRead(_ action: (@Sendable () -> Void)?) {
      state.withLock { $0.afterRead = action }
    }

    func fail(reading: AgentControlProblem? = nil, writing: AgentControlProblem? = nil) {
      state.withLock { ($0.readProblem, $0.writeProblem) = (reading, writing) }
    }

    func read() throws(AgentControlProblem) -> Data? {
      let state = state.withLock { $0 }
      if let problem = state.readProblem { throw problem }
      state.afterRead?()
      return state.data
    }

    func write(_ data: Data, replacingEntry: Bool) throws(AgentControlProblem) {
      let problem: AgentControlProblem? = state.withLock { state in
        if let problem = state.writeProblem { return problem }
        guard replacingEntry == (state.data != nil) else { return .refused(code: -1) }
        state.data = data
        state.written.append(data)
        return nil
      }
      if let problem { throw problem }
    }
  }

  @Suite struct AgentControlStoreTests {
    private static let ourTool = AgentPeerKey.pairedGrant(
      grantID: AgentPeerVerifier.sharedCLIBucketID)
    private static let unreadable: [AgentControlProblem] = [
      .locked, .refused(code: -25293), .damaged, .newer, .notAvailable,
    ]

    private let home = UUID()
    private let work = UUID()
    private let vault = AgentTestVault()

    private var lockFile: URL { vault.folder.appendingPathComponent(AgentTestVault.lockName) }
    private var markFile: URL { vault.folder.appendingPathComponent(AgentTestVault.markName) }

    private func open() -> AgentControlStore {
      AgentControlStore(vault: vault, channel: .stable)
    }

    private func approval(
      _ agent: AgentPeerKey = Self.ourTool, in profile: UUID,
      _ lifetime: AgentApprovalLifetime = .always, level: AgentPermissionLevel = .ask,
      digests: [String] = []
    ) -> AgentApproval {
      AgentApproval(
        peerKey: agent, profileID: profile, level: level, lifetime: lifetime,
        displayName: "Tool", trustTier: .cliWrapper, programDigests: digests)
    }

    private func stop(
      _ agent: AgentPeerKey = Self.ourTool, in profile: UUID, digests: [String] = []
    ) -> AgentUserStop {
      AgentUserStop(
        peerKey: agent, profileID: profile, displayName: "Tool", trustTier: .cliWrapper,
        programDigests: digests)
    }

    private static func program(
      path: String?, code: String?, team: String? = nil
    ) -> VerifiedAgentPeer {
      VerifiedAgentPeer(
        peerKey: .pairedGrant(grantID: UUID()),
        trustTier: team == nil ? .adHocOrUnsigned : .verifiedTeamApp,
        rateLimitBucket: team.map { .provenApp(teamID: $0, signingID: "com.example.notes") }
          ?? .localUnverifiedBucket,
        displayName: "Notes", cdHashHex: code, executablePath: path, pid: 1, pidVersion: 1)
    }

    /// Home and work are on, our tool may use both, and the user stopped it at work.
    private func used() throws -> AgentControlStore {
      let store = open()
      for profile in [home, work] {
        try store.turnOn(in: profile)
        try store.allow(approval(in: profile))
      }
      try store.stop(stop(in: work))
      return store
    }

    // MARK: - The ordinary way

    @Test func everythingIsOffUntilTheUserTurnsItOn() throws {
      let store = open()
      #expect(!store.isOn(in: home))
      #expect(store.problem == nil)
      #expect(vault.data == nil)
      try store.turnOn(in: home)
      #expect(store.isOn(in: home))
      #expect(!store.isOn(in: work))
      #expect(open().isOn(in: home))
    }

    @Test func theNextStartKnowsWhatTheUserDecided() throws {
      _ = try used()
      let store = open()
      #expect(store.isOn(in: home) && store.isOn(in: work))
      #expect(store.approvals().map(\.profileID) == [home])
      #expect(store.stops.map(\.profileID) == [work])
    }

    @Test func aPermissionUntilQuitIsNotSaved() throws {
      let store = open()
      try store.turnOn(in: home)
      let writes = vault.writes
      try store.allow(approval(in: home, .untilQuit))
      #expect(store.approvals().map(\.lifetime) == [.untilQuit])
      #expect(vault.writes == writes)
      #expect(open().approvals().isEmpty)
      // Each kind replaces the other one.
      try store.allow(approval(in: home, .always))
      #expect(store.approvals().map(\.lifetime) == [.always])
      try store.allow(approval(in: home, .untilQuit))
      #expect(store.approvals().map(\.lifetime) == [.untilQuit])
      #expect(open().approvals().isEmpty)
    }

    @Test(arguments: [
      AgentPeerKey.pairedGrant(grantID: UUID()),
      .pairedGrant(grantID: AgentPeerVerifier.previewCLIBucketID),
      .verifiedCode(teamID: "TEAM123456", signingID: "com.example.notes", requirementHashHex: "aa"),
    ])
    func onlyOurToolGetsAPermissionThatStays(other: AgentPeerKey) throws {
      let store = open()
      try store.turnOn(in: home)
      #expect(throws: AgentControlStoreError.onlyForOurTool) {
        try store.allow(approval(other, in: home))
      }
      #expect(store.approvals().isEmpty)
      // An entry that says so anyway is not believed.
      var entry = AgentControlEntry()
      entry.apply(.turnOn(home))
      entry.apply(.allow(approval(other, in: home)))
      vault.data = try entry.encoded()
      #expect(open().problem == .damaged)
      #expect(open().approvals().isEmpty)
    }

    @Test func thereIsNoPermissionWhereAIControlIsOff() throws {
      let store = try used()
      for lifetime in [AgentApprovalLifetime.untilQuit, .always] {
        #expect(throws: AgentControlStoreError.profileIsOff) {
          try store.allow(approval(in: UUID(), lifetime))
        }
      }
      try store.turnOff(in: home)
      #expect(store.approvals().isEmpty)
      try store.turnOn(in: home)
      #expect(store.approvals().isEmpty)
      #expect(open().approvals().isEmpty)
    }

    @Test func takingAPermissionBack() throws {
      let store = try used()
      let other = AgentPeerKey.pairedGrant(grantID: UUID())
      try store.allow(approval(other, in: home, .untilQuit))
      try store.forget(AgentApprovalKey(peerKey: Self.ourTool, profileID: home))
      #expect(store.approvals().map(\.peerKey) == [other])
      try store.forgetAll()
      #expect(store.approvals().isEmpty)
      #expect(store.isOn(in: home))
      #expect(open().approvals().isEmpty)
      #expect(open().stops.count == 1)
    }

    @Test func aDeletedProfileLeavesNothing() throws {
      let store = try used()
      try store.deleteProfile(work)
      let text = String(decoding: try #require(vault.data), as: UTF8.self)
      #expect(!text.contains(work.uuidString))
      #expect(text.contains(home.uuidString))
      #expect(store.stops.isEmpty)
    }

    // MARK: - An entry that cannot be read

    @Test(arguments: unreadable)
    func everythingIsOffAndNothingIsWrittenOver(problem: AgentControlProblem) throws {
      _ = try used()
      let (before, writes) = (vault.data, vault.writes)
      vault.fail(reading: problem)
      let store = open()
      #expect(store.problem == problem)
      #expect(!store.isOn(in: home))
      #expect(store.approvals().isEmpty)
      #expect(throws: problem) { try store.turnOn(in: home) }
      #expect(throws: AgentControlStoreError.profileIsOff) {
        try store.allow(approval(in: home, .untilQuit))
      }
      #expect(vault.data == before && vault.writes == writes)

      vault.fail()
      store.reload()
      #expect(store.problem == nil)
      #expect(store.isOn(in: home))
      #expect(store.stops.map(\.profileID) == [work])
    }

    /// The user can still say no. It counts at once and is saved as soon as that is possible.
    @Test(arguments: unreadable)
    func whatTheUserTakesAwayIsNotForgotten(problem: AgentControlProblem) throws {
      let store = try used()
      vault.fail(reading: problem)
      #expect(throws: problem) { try store.stop(stop(in: home)) }
      #expect(throws: problem) { try store.turnOff(in: work) }
      #expect(store.stops.map(\.profileID) == [work, home])
      #expect(!store.isOn(in: home) && !store.isOn(in: work))
      #expect(store.approvals().isEmpty)
      #expect(store.hasUnsavedChanges)
      vault.fail()
      store.reload()
      #expect(!store.hasUnsavedChanges)
      #expect(store.isOn(in: home) && !store.isOn(in: work))
      #expect(open().stops.map(\.profileID) == [work, home])
      #expect(!open().isOn(in: work))
    }

    @Test func aLowerPermissionCountsEvenIfItCannotBeSaved() throws {
      let store = try used()
      var lower = approval(in: home)
      lower.level = .read
      vault.fail(writing: .locked)
      #expect(throws: AgentControlProblem.locked) { try store.allow(lower) }
      #expect(store.approvals().isEmpty)
      vault.fail()
      try store.allow(lower)
      #expect(open().approvals().map(\.level) == [.read])
      // A higher one counts only once it is saved.
      vault.fail(writing: .locked)
      #expect(throws: AgentControlProblem.locked) { try store.allow(approval(in: home)) }
      #expect(store.approvals().map(\.level) == [.read])
    }

    @Test func aNoCountsEvenIfItCannotBeSaved() throws {
      let store = try used()
      vault.fail(writing: .refused(code: -1))
      #expect(throws: AgentControlProblem.self) { try store.turnOff(in: work) }
      #expect(throws: AgentControlProblem.self) { try store.stop(stop(in: home)) }
      #expect(throws: AgentControlProblem.self) { try store.forgetAll() }
      #expect(store.isOn(in: home) && !store.isOn(in: work))
      #expect(store.approvals().isEmpty)
      #expect(store.stops.count == 2)
      #expect(store.unsavedChangesText != nil)
      // A yes counts only once it is saved.
      #expect(throws: AgentControlProblem.self) { try store.turnOn(in: work) }
      #expect(throws: AgentControlProblem.self) { try store.allow(approval(in: home)) }
      #expect(throws: AgentControlProblem.self) {
        try store.letBackIn(AgentApprovalKey(peerKey: Self.ourTool, profileID: home))
      }
      #expect(!store.isOn(in: work))
      #expect(store.approvals().isEmpty)
      #expect(store.stops.count == 2)

      // The order stays the one in which the user decided.
      vault.fail()
      try store.turnOn(in: work)
      #expect(store.isOn(in: work))
      #expect(store.approvals().isEmpty)
      #expect(open().isOn(in: work))
      #expect(open().approvals().isEmpty)
      #expect(open().stops.count == 2)
      #expect(store.unsavedChangesText == nil)
    }

    /// Otherwise the next start would know the permission, but not the stop.
    @Test(arguments: [AgentControlProblem.locked, .refused(code: -1)])
    func aNoThatWasNeverSavedTurnsEverythingOffAtTheNextStart(problem: AgentControlProblem) throws {
      let store = try used()
      let other = open()
      vault.fail(writing: problem)
      #expect(throws: problem) { try store.stop(stop(in: home)) }
      // Another copy of Shaar that saves something meanwhile does not hide it.
      vault.fail()
      try other.turnOn(in: UUID())
      for _ in 0..<2 {
        let next = open()
        #expect(next.problem == nil)
        #expect(!next.isOn(in: home) && !next.isOn(in: work))
        #expect(next.stops.map(\.profileID) == [work])
        try next.turnOn(in: home)
        #expect(next.approvals().isEmpty)
        try next.turnOff(in: home)
      }
    }

    @Test func aNoThatIsSavedLaterTurnsNothingElseOff() throws {
      let store = try used()
      vault.fail(writing: .locked)
      #expect(throws: AgentControlProblem.locked) { try store.stop(stop(in: home)) }
      vault.fail()
      store.reload()
      #expect(open().isOn(in: home))
      #expect(open().stops.count == 2)
      // A yes that fails leaves no mark.
      vault.fail(writing: .locked)
      #expect(throws: AgentControlProblem.locked) { try store.turnOn(in: UUID()) }
      vault.fail()
      #expect(open().isOn(in: home))
    }

    @Test func turningOffAndOnAgainBringsNoPermissionBack() throws {
      let store = try used()
      try store.allow(approval(.pairedGrant(grantID: UUID()), in: home, .untilQuit))
      vault.fail(writing: .locked)
      #expect(throws: AgentControlProblem.locked) { try store.turnOff(in: home) }
      vault.fail()
      try store.turnOn(in: home)
      #expect(store.approvals().isEmpty)
    }

    private static let damaged = [
      "", "{", "[]", "null", #"{"version":1}"#,
      #"{"version":1,"profiles":[],"approvals":[],"stops":[]}"#,
      #"{"version":0,"number":1,"profiles":[],"approvals":[],"stops":[]}"#,
      #"{"number":1,"profiles":[],"approvals":[],"stops":[]}"#,
      #"{"version":1,"number":1,"profiles":["x"],"approvals":[],"stops":[]}"#,
      #"{"version":1,"number":1,"profiles":[],"approvals":[],"stops":[{}]}"#,
      // Something this Shaar does not know and would drop with the next change.
      #"{"version":1,"number":1,"profiles":[],"approvals":[],"stops":[],"pauses":[]}"#,
    ]

    @Test(arguments: damaged)
    func aDamagedEntryIsNotAnEmptyOne(text: String) throws {
      vault.data = Data(text.utf8)
      let store = open()
      #expect(store.problem == .damaged)
      #expect(throws: AgentControlProblem.damaged) { try store.turnOn(in: home) }
      #expect(vault.data == Data(text.utf8))
    }

    /// Counting up from the largest number would end Shaar before it can save a no.
    @Test(arguments: [Int.max, 1_000_000_001, -1, Int.min])
    func aNumberThatShaarNeverWroteIsDamage(number: Int) throws {
      try open().turnOn(in: home)
      let text = String(decoding: try #require(vault.data), as: UTF8.self)
      vault.data = Data(text.replacing(#""number":1"#, with: #""number":\#(number)"#).utf8)
      #expect(vault.data != Data(text.utf8))
      let store = open()
      #expect(store.problem == .damaged)
      #expect(throws: AgentControlProblem.damaged) { try store.turnOff(in: home) }
    }

    @Test func theHighestNumberStillAllowsANo() throws {
      try open().turnOn(in: home)
      let text = String(decoding: try #require(vault.data), as: UTF8.self)
      vault.data = Data(text.replacing(#""number":1"#, with: #""number":1000000000"#).utf8)
      try open().turnOff(in: home)
      #expect(open().problem == nil)
      #expect(!open().isOn(in: home))
    }

    @Test func anOlderShaarLeavesTheEntryOfANewerOneAlone() throws {
      let text = #"{"version":2,"stops":{"new":"shape"}}"#
      vault.data = Data(text.utf8)
      let store = open()
      #expect(store.problem == .newer)
      #expect(throws: AgentControlProblem.newer) { try store.turnOn(in: home) }
      #expect(throws: AgentControlProblem.newer) { try store.turnOff(in: home) }
      #expect(throws: AgentControlProblem.newer) { try store.startAgain() }
      #expect(vault.data == Data(text.utf8))
    }

    @Test func onlyTheUserStartsAgain() throws {
      vault.data = Data("{".utf8)
      let store = open()
      #expect(throws: AgentControlProblem.self) { try store.stop(stop(in: home)) }
      try store.startAgain()
      #expect(store.problem == nil)
      #expect(!store.isOn(in: home))
      #expect(!vault.hasMark)
      // What the user stopped meanwhile is still known, and nothing else is turned off later.
      #expect(open().stops.map(\.profileID) == [home])
      try store.turnOn(in: home)
      #expect(open().isOn(in: home))
    }

    @Test func anotherCopyTakesTheEntryThatStartsAgainForANewOne() throws {
      let (store, other) = (try used(), open())
      vault.data = Data("{".utf8)
      store.reload()
      try store.startAgain()
      other.reload()
      #expect(other.problem == nil)
      #expect(!other.isOn(in: home))
    }

    /// Something else put the entry right before the user chose to start again.
    @Test func startingAgainTakesOverAnEntryThatIsFineAgain() throws {
      let store = open()
      try store.turnOn(in: home)
      try store.allow(approval(.pairedGrant(grantID: UUID()), in: home, .untilQuit))
      let other = open()
      try other.stop(stop(in: work))
      try other.turnOff(in: home)
      let good = vault.data
      vault.data = Data("{".utf8)
      store.reload()
      #expect(store.problem == .damaged)
      vault.data = good
      try store.startAgain()
      #expect(vault.data == good)
      #expect(store.problem == nil)
      #expect(!store.isOn(in: home))
      #expect(store.approvals().isEmpty)
      #expect(store.stops.map(\.profileID) == [work])
    }

    /// The other copy starts again and saves a stop before this one has the lock.
    @Test func startingAgainLeavesAnEntryAloneThatIsFineByThen() throws {
      let store = try used()
      var entry = try AgentControlEntry(saved: #require(vault.data))
      entry.apply(.stop(stop(in: home)))
      entry.countUp()
      let repaired = try entry.encoded()
      vault.data = Data("{".utf8)
      store.reload()
      vault.beforeLock { [vault] in vault.data = repaired }
      try store.startAgain()
      #expect(vault.data == repaired)
      #expect(store.problem == nil)
      #expect(store.stops.map(\.profileID) == [work, home])
    }

    @Test func whatTheUserAllowsWhileShaarStartsAgainCounts() throws {
      let store = open()
      vault.data = Data("{".utf8)
      store.reload()
      try during({ try store.startAgain() }, [{ [home] in try store.turnOn(in: home) }])
      #expect(open().isOn(in: home))
    }

    @Test func startingAgainDoesNotTouchAnEntryThatIsFineOrLocked() throws {
      let store = try used()
      let before = vault.data
      try store.startAgain()
      #expect(vault.data == before)
      vault.fail(reading: .locked)
      #expect(throws: AgentControlProblem.locked) { try store.startAgain() }
      #expect(vault.data == before)
    }

    @Test func aNewMacStartsWithEverythingOff() throws {
      _ = try used()
      vault.data = nil
      let store = open()
      #expect(store.problem == nil)
      #expect(!store.isOn(in: home))
      #expect(store.approvals().isEmpty)
    }

    /// Only the stops come back. In doubt everything else is off.
    @Test func anEntryDeletedWhileShaarRunsTakesNoStopWithIt() throws {
      let store = try used()
      vault.data = nil
      store.reload()
      for store in [store, open()] {
        #expect(store.problem == nil)
        #expect(store.stops.map(\.profileID) == [work])
        #expect(!store.isOn(in: home) && !store.isOn(in: work))
        #expect(store.approvals().isEmpty)
      }
    }

    /// An older entry could lack a stop. A running Shaar notices it.
    @Test func anOldEntryPutBackTurnsEverythingOff() throws {
      let store = open()
      try store.turnOn(in: home)
      let old = vault.data
      try store.stop(stop(in: home))
      vault.data = old
      store.reload()
      #expect(store.problem == .damaged)
      #expect(!store.isOn(in: home))
      #expect(vault.data == old)
      try store.startAgain()
      #expect(!store.isOn(in: home))
      #expect(open().stops.map(\.profileID) == [home])
    }

    // MARK: - Two copies of Shaar

    /// How long the store waits for the lock before it gives up. After that it saves a stop without
    /// it. On a busy computer the other copy can need longer, and then a test says nothing.
    private static let patience = Duration.milliseconds(500)
    private static let manyTries = 0..<50

    /// Both read, change and write at the same time. Without the lock the later one would drop the
    /// stop that the other one just saved.
    @Test func twoCopiesThatSaveAtTheSameTimeLoseNoStop() async throws {
      var rounds = 0
      for _ in Self.manyTries {
        let vault = AgentTestVault()
        vault.afterRead { usleep(300) }
        let (first, second) = (stop(in: UUID()), stop(in: UUID()))
        async let one = Self.save(first, in: vault)
        async let other = Self.save(second, in: vault)
        guard try await max(one, other) < Self.patience else { continue }
        rounds += 1
        let saved = AgentControlStore(vault: vault, channel: .stable).stops
        #expect(Set(saved.map(\.profileID)) == [first.profileID, second.profileID])
      }
      #expect(rounds > 0, "the computer was too busy every time")
    }

    /// As a copy of Shaar of its own. Returns how long it took.
    private static func save(
      _ stop: AgentUserStop, in vault: AgentTestVault
    ) async throws -> Duration {
      try await onOwnThread {
        let store = AgentControlStore(vault: vault, channel: .stable)
        return try ContinuousClock().measure { try store.stop(stop) }
      }
    }

    /// The other copy saves between the moment this one looks and the moment it writes.
    @Test func whatTheOtherCopySavedLastIsReadAgain() throws {
      let (first, second) = (open(), open())
      let other = stop(in: work)
      vault.afterRead { [vault] in
        vault.afterRead(nil)
        try? second.stop(other)
      }
      try first.stop(stop(in: home))
      #expect(Set(open().stops.map(\.profileID)) == [home, work])
    }

    @Test func aCopyWaitsUntilTheOtherOneHasSaved() throws {
      let store = open()
      for _ in Self.manyTries {
        let lock = try vault.lock(patience: .seconds(600))
        vault.beforeLock {
          Thread.detachNewThread {
            usleep(50_000)
            try? lock.close()
          }
        }
        let start = ContinuousClock.now
        do {
          try store.turnOn(in: home)
          #expect(open().isOn(in: home))
          return
        } catch AgentControlProblem.cannotLock {
          try #require(.now - start >= Self.patience, "it gave up too early")
        }
      }
      Issue.record("It never got the lock")
    }

    @Test func aProgramThatHoldsTheLockKeepsNoStopFromBeingSaved() throws {
      let store = try used()
      let saved = vault.data
      let lock = try vault.lock()
      defer { try? lock.close() }
      let held = AgentControlProblem.cannotLock(lockFile.path)
      #expect(throws: held) { try store.turnOn(in: UUID()) }
      #expect(held.text.contains(lockFile.path))
      #expect(store.isOn(in: home))
      vault.data = Data("{".utf8)
      store.reload()
      #expect(throws: held) { try store.startAgain() }
      vault.data = saved
      store.reload()
      try store.stop(stop(in: home))
      #expect(open().stops.map(\.profileID) == [work, home])
    }

    /// Nobody can say then whether another copy of Shaar writes over it at the same moment.
    @Test func aNoThatWasSavedWithoutTheLockCountsAsNotSaved() throws {
      let store = try used()
      let lock = try vault.lock()
      try store.stop(stop(in: home))
      let saved = try AgentControlEntry(saved: #require(vault.data))
      #expect(saved.stops.map(\.profileID) == [work, home])
      #expect(store.unsavedChangesText != nil)
      #expect(FileManager.default.fileExists(atPath: markFile.path))
      // The other copy still has the lock and could be about to write.
      store.reload()
      #expect(store.unsavedChangesText != nil)
      try lock.close()
      // The next look finds it.
      store.reload()
      #expect(store.unsavedChangesText == nil)
      #expect(!FileManager.default.fileExists(atPath: markFile.path))
      #expect(open().isOn(in: home) && open().stops.count == 2)
    }

    @Test(arguments: [true, false], 1...2)
    func aNoThatWasLostWithoutTheLockIsNotForgotten(quits: Bool, changes: Int) throws {
      let store = try used()
      let (before, lock) = (vault.data, try vault.lock())
      try store.stop(stop(in: home))
      try lock.close()
      // The other copy had read the entry before the stop was in it, and writes it now.
      var other = try AgentControlEntry(saved: #require(before))
      for _ in 0..<changes {
        other.apply(.turnOn(UUID()))
        other.countUp()
      }
      vault.data = try other.encoded()
      if quits {
        #expect(!open().isOn(in: home) && !open().isOn(in: work))
      } else {
        store.reload()
        #expect(store.unsavedChangesText == nil)
        #expect(open().stops.map(\.profileID) == [work, home])
        #expect(open().isOn(in: home))
      }
    }

    /// Otherwise a stopped program could make this copy write over what another one saves.
    @Test func aQuestionOfAProgramWritesNothingWithoutTheLock() throws {
      let store = open()
      let program = Self.program(path: "/tmp/a", code: "aa")
      try store.turnOn(in: home)
      let lock = try vault.lock()
      defer { try? lock.close() }
      try store.stop(stop(program.peerKey, in: home, digests: program.programDigests))
      let writes = vault.writes
      #expect(store.isStopped(Self.program(path: "/tmp/b", code: "aa"), profileID: home))
      #expect(vault.writes == writes)
      #expect(store.unsavedChangesText != nil)
    }

    /// Otherwise a stopped program could make all others wait by connecting from new places.
    @Test func nobodyWaitsWhileAnotherProgramHoldsTheLock() throws {
      let store = open()
      let program = Self.program(path: "/tmp/a", code: "aa")
      try store.turnOn(in: home)
      try store.stop(stop(program.peerKey, in: home, digests: program.programDigests))
      let lock = try vault.lock()
      let writes = vault.writes
      let time = ContinuousClock().measure {
        for number in 0..<100 {
          let next = Self.program(path: "/tmp/new\(number)", code: "aa")
          #expect(store.isStopped(next, profileID: home))
        }
      }
      // Waiting for the lock each time would take 50 seconds.
      #expect(time < .seconds(40))
      #expect(vault.writes == writes, "the other copy could be saving a stop")
      try lock.close()
    }

    @Test func nobodyWaitsForAChangeThatHasItsTurn() throws {
      let store = open()
      try store.turnOn(in: home)
      let answers = Mutex((all: [Bool](), atOnce: [Bool]()))
      try withExtendedLifetime(answers) {
        let ask = { @Sendable [home] in
          let isOn = store.isOn(in: home)
          answers.withLock { $0.all.append(isOn) }
        }
        try during(
          { try store.turnOn(in: work) }, [ask, { [home] in try store.turnOff(in: home) }, ask],
          then: { answers.withLock { $0.atOnce = $0.all } })
      }
      // A no counts before it is saved.
      #expect(answers.withLock(\.atOnce) == [true, false])
      #expect(!open().isOn(in: home) && open().isOn(in: work))
    }

    /// The user says yes and then no, while another copy of Shaar holds the lock.
    @Test(arguments: [AgentApprovalLifetime.untilQuit, .always])
    func theLastAnswerOfTheUserCounts(lifetime: AgentApprovalLifetime) throws {
      let store = open()
      try store.turnOn(in: home)
      let lock = try vault.lock()
      let approval = approval(in: home, lifetime)
      let yes = Meanwhile { try store.allow(approval) }
      let no = Meanwhile { try store.forget(approval.key) }
      try lock.close()
      try? yes.finish()
      try no.finish()
      #expect(store.approvals().isEmpty)
      #expect(open().approvals().isEmpty)
    }

    private enum Yes: CaseIterable { case turnOn, allow, allowUntilQuit, edit, letBackIn }
    private enum No: CaseIterable { case turnOff, deleteProfile, forget, forgetAll, stop, lower }

    /// Every yes with each no that takes it back.
    private static let takenBack: [(Yes, No)] =
      [
        (.turnOn, .turnOff), (.turnOn, .deleteProfile), (.letBackIn, .stop),
      ]
      + [Yes.allow, .allowUntilQuit, .edit].flatMap { yes in
        [No.turnOff, .deleteProfile, .forget, .forgetAll, .lower].map { (yes, $0) }
      }

    private func say(_ yes: Yes, to store: AgentControlStore) throws {
      switch yes {
      case .turnOn: try store.turnOn(in: home)
      case .allow: try store.allow(approval(in: home))
      case .allowUntilQuit: try store.allow(approval(in: home, .untilQuit))
      case .edit: try store.edit(approval(in: home).key, level: .ask)
      case .letBackIn: try store.letBackIn(approval(in: home).key)
      }
    }

    private func say(_ no: No, to store: AgentControlStore) throws {
      switch no {
      case .turnOff: try store.turnOff(in: home)
      case .deleteProfile: try store.deleteProfile(home)
      case .forget: try store.forget(approval(in: home).key)
      case .forgetAll: try store.forgetAll()
      case .stop: try store.stop(stop(in: home))
      case .lower: try store.allow(approval(in: home, level: .read))
      }
    }

    /// Whether an entry says what the user took back.
    private func contains(_ yes: Yes, _ entry: AgentControlEntry) -> Bool {
      switch yes {
      case .turnOn: entry.isOn(in: home)
      case .allow, .allowUntilQuit, .edit: entry.approvals.contains { $0.level == .ask }
      case .letBackIn: entry.stops.isEmpty
      }
    }

    /// Runs `change`. When it has its turn and asks for the lock, the user does all of `others`.
    private func during(
      _ change: () throws -> Void, _ others: [@Sendable () throws -> Void],
      then look: @escaping @Sendable () -> Void = {}
    ) throws {
      let waiting = Mutex<[Meanwhile]>([])
      try withExtendedLifetime(waiting) {
        vault.beforeLock {
          for other in others {
            let meanwhile = Meanwhile(other)
            waiting.withLock { $0.append(meanwhile) }
          }
          look()
        }
        let result = Result(catching: change)
        #expect(waiting.withLock(\.count) == others.count)
        for other in waiting.withLock({ $0 }) { try other.finish() }
        try result.get()
      }
    }

    /// Shaar could end right after the yes was written. The next start would then follow it.
    @Test(.serialized, arguments: takenBack)
    private func aYesThatWasTakenBackIsNeverWritten(yes: Yes, no: No) throws {
      let store = open()
      if yes != .turnOn { try store.turnOn(in: home) }
      if yes == .letBackIn { try store.stop(stop(in: home)) }
      if yes == .allowUntilQuit { try store.allow(approval(in: home)) }
      if yes == .edit { try store.allow(approval(in: home, level: .read)) }
      let before = vault.writes
      #expect(throws: AgentControlStoreError.takenBack) {
        try during({ try say(yes, to: store) }, [{ try say(no, to: store) }])
      }
      for data in vault.written.dropFirst(before) {
        #expect(!contains(yes, try AgentControlEntry(saved: data)))
      }
      #expect(!store.approvals().contains { $0.level == .ask })
    }

    // MARK: - Changing a permission that is there

    /// What the user changes in Settings: more, less, or shorter.
    private enum Edit: CaseIterable { case more, less, shorter }

    private func say(_ edit: Edit, to store: AgentControlStore) throws {
      let key = approval(in: home).key
      switch edit {
      case .more: try store.edit(key, level: .full)
      case .less: try store.edit(key, level: .read)
      case .shorter: try store.edit(key, lifetime: .untilQuit)
      }
    }

    private func allowed() throws -> AgentControlStore {
      let store = open()
      try store.turnOn(in: home)
      try store.allow(approval(in: home))
      return store
    }

    /// The other copy saves right before this one gets the lock.
    @Test(arguments: Edit.allCases)
    private func anEditDoesNotBringBackWhatIsRemovedMeanwhile(edit: Edit) throws {
      let store = try allowed()
      let (other, key) = (open(), approval(in: home).key)
      vault.beforeLock { try? other.forget(key) }
      #expect(throws: AgentControlStoreError.permissionIsGone) { try say(edit, to: store) }
      #expect(store.approvals().isEmpty)
      #expect(open().approvals().isEmpty)
    }

    @Test func anEditLeavesTheOtherPartAsItIsSavedNow() throws {
      let store = try allowed()
      let (other, key) = (open(), approval(in: home).key)
      vault.beforeLock { try? other.edit(key, level: .read) }
      try store.edit(key, lifetime: .untilQuit)
      #expect(store.approvals().map(\.level) == [.read])
      #expect(store.approvals().map(\.lifetime) == [.untilQuit])
      #expect(open().approvals().isEmpty)
      try store.edit(key, lifetime: .always)
      #expect(open().approvals().map(\.level) == [.read])
    }

    /// The lower level would otherwise be lost.
    @Test func editsOfTheLevelAndTheDurationBothCount() throws {
      let store = try allowed()
      let key = approval(in: home).key
      try during(
        { try store.edit(key, level: .read) }, [{ try store.edit(key, lifetime: .untilQuit) }])
      #expect(store.approvals().map(\.level) == [.read])
      #expect(store.approvals().map(\.lifetime) == [.untilQuit])
    }

    /// The earlier permission would otherwise count until the lock is free.
    @Test(arguments: Edit.allCases)
    private func lessCountsWhileTheEditWaits(edit: Edit) throws {
      let store = try allowed()
      let seen = Mutex<[AgentApproval]?>(nil)
      try withExtendedLifetime(seen) {
        vault.beforeLock { seen.withLock { $0 = store.approvals() } }
        try say(edit, to: store)
      }
      #expect(seen.withLock { $0 }?.isEmpty == (edit != .more))
      #expect(store.approvals().count == 1)
    }

    @Test(arguments: Edit.allCases)
    private func lessCountsEvenIfItCannotBeSaved(edit: Edit) throws {
      let store = try allowed()
      vault.fail(writing: .locked)
      #expect(throws: AgentControlProblem.locked) { try say(edit, to: store) }
      #expect(store.approvals().map(\.level) == (edit == .more ? [.ask] : []))
      vault.fail()
      store.reload()
      #expect(open().approvals().map(\.level) == (edit == .more ? [.ask] : []))
    }

    @Test func anEditCannotMakeAPermissionStayForAnotherProgram() throws {
      let store = try allowed()
      let other = approval(.pairedGrant(grantID: UUID()), in: home, .untilQuit)
      try store.allow(other)
      #expect(throws: AgentControlStoreError.onlyForOurTool) {
        try store.edit(other.key, lifetime: .always)
      }
      try store.edit(other.key, level: .full)
      #expect(store.approval(for: other.key)?.level == .full)
      #expect(store.approval(for: other.key)?.lifetime == .untilQuit)
      #expect(!open().approvals().contains { $0.key == other.key })
    }

    @Test func aNoAboutSomethingElseLetsTheYesThrough() throws {
      let store = try used()
      try store.turnOff(in: home)
      try during({ try store.turnOn(in: home) }, [{ [work] in try store.turnOff(in: work) }])
      #expect(open().isOn(in: home) && !open().isOn(in: work))
    }

    /// Both wait, in whichever order they get their turn.
    @Test func aYesAfterANoStands() throws {
      let store = try used()
      try during(
        { try store.turnOn(in: UUID()) },
        [{ [home] in try store.turnOff(in: home) }, { [home] in try store.turnOn(in: home) }])
      #expect(store.isOn(in: home) && open().isOn(in: home))
      #expect(open().approvals().allSatisfy { $0.profileID != home })
    }

    /// The higher permission would otherwise count until the other change is through.
    @Test(.serialized, arguments: [AgentApprovalLifetime.untilQuit, .always])
    func aLowerPermissionDoesNotWaitForOtherChanges(lifetime: AgentApprovalLifetime) throws {
      let store = open()
      try store.turnOn(in: home)
      try store.allow(approval(in: home, lifetime, level: .full))
      let lower = approval(in: home, lifetime, level: .read)
      let seen = Mutex<[AgentApproval]?>(nil)
      try withExtendedLifetime(seen) {
        try during(
          { try store.turnOn(in: work) }, [{ try store.allow(lower) }],
          then: { seen.withLock { $0 = store.approvals() } })
      }
      #expect(seen.withLock { $0 } == [])
      #expect(store.approvals().map(\.level) == [.read])
    }

    /// The program is known until Shaar quits, and it is saved with the next change.
    @Test func aStoppedProgramThatMovesTurnsNothingOff() throws {
      let store = open()
      let original = Self.program(path: "/tmp/a", code: "aa")
      let updated = Self.program(path: "/tmp/b", code: "bb")
      try store.turnOn(in: home)
      try store.stop(stop(original.peerKey, in: home, digests: original.programDigests))
      vault.fail(writing: .locked)
      #expect(store.isStopped(Self.program(path: "/tmp/b", code: "aa"), profileID: home))
      #expect(store.isStopped(updated, profileID: home))
      #expect(store.unsavedChangesText == nil)
      #expect(!FileManager.default.fileExists(atPath: markFile.path))
      vault.fail()
      #expect(open().isOn(in: home))
      #expect(!open().isStopped(updated, profileID: home))
      store.reload()
      #expect(open().isStopped(updated, profileID: home))
    }

    // MARK: - The file that says that a no was not saved

    /// Otherwise AI control would be off after every start and nobody would know why.
    @Test func aFolderInPlaceOfTheMarkIsReported() throws {
      let store = try used()
      try FileManager.default.createDirectory(
        at: markFile.appendingPathComponent("x"), withIntermediateDirectories: true)
      let next = open()
      let problem = AgentControlProblem.inTheWay(markFile.path)
      #expect(next.problem == problem)
      #expect(problem.text.contains(markFile.path))
      let before = vault.data
      #expect(throws: problem) { try next.turnOn(in: home) }
      #expect(vault.data == before)
      try FileManager.default.removeItem(at: markFile)
      next.reload()
      #expect(next.problem == nil)
      #expect(!next.isOn(in: home))
      #expect(next.stops.count == store.stops.count)
      try next.turnOn(in: home)
      #expect(open().isOn(in: home))
    }

    @Test func aMarkThatCannotBeCheckedCountsAsAMark() throws {
      _ = try used()
      try Data().write(to: markFile)
      #expect(chmod(markFile.path, 0) == 0)
      #expect(!open().isOn(in: home))
      #expect(open().problem == nil)
    }

    @Test func twoCopiesDoNotUndoWhatTheOtherSaved() throws {
      let first = try used()
      let second = open()
      try second.stop(stop(in: home))
      try second.turnOff(in: work)
      try first.allow(approval(.pairedGrant(grantID: UUID()), in: home, .untilQuit))
      try first.forget(AgentApprovalKey(peerKey: Self.ourTool, profileID: home))
      for store in [first, open()] {
        #expect(store.stops.map(\.profileID) == [work, home])
        #expect(store.isOn(in: home) && !store.isOn(in: work))
      }
      #expect(throws: AgentControlStoreError.profileIsOff) {
        try first.allow(approval(in: work))
      }
    }

    /// The other copy turned the profile off a moment ago, and this one does not know it yet.
    @Test(arguments: [AgentApprovalLifetime.untilQuit, .always])
    func aLatePermissionDoesNotWaitForTheProfileToBeTurnedOnAgain(
      lifetime: AgentApprovalLifetime
    ) throws {
      let first = try used()
      try first.forgetAll()
      try open().turnOff(in: home)
      #expect(throws: AgentControlStoreError.profileIsOff) {
        try first.allow(approval(in: home, lifetime))
      }
      try first.turnOn(in: home)
      #expect(first.approvals().isEmpty)
    }

    /// The other copy turns the profile off, and on again before or after this one looks.
    @Test(arguments: [true, false])
    func aPermissionUntilQuitEndsWhenTheOtherCopyTurnsTheProfileOff(looks: Bool) throws {
      let (first, second) = (open(), open())
      try first.turnOn(in: home)
      try first.allow(approval(.pairedGrant(grantID: UUID()), in: home, .untilQuit))
      try second.turnOff(in: home)
      if looks { first.reload() }
      try second.turnOn(in: home)
      first.reload()
      #expect(first.isOn(in: home))
      #expect(first.approvals().isEmpty)
    }

    /// Without the lock, for example because another program holds it, a copy can write over what
    /// this one saved. It then has the same number.
    @Test func aNoThatTheOtherCopyWroteOverIsSavedAgain() throws {
      let first = open()
      try first.turnOn(in: home)
      let before = vault.data
      try first.stop(stop(in: home))
      vault.data = before
      try open().turnOn(in: work)
      #expect(open().stops.isEmpty)
      first.reload()
      #expect(first.stops.map(\.profileID) == [home])
      #expect(open().stops.map(\.profileID) == [home])
      #expect(open().isOn(in: work))
    }

    /// This copy wrote the stop, but the other one saved something later that counts.
    @Test func whatTheOtherCopySavedLaterIsNotUndone() throws {
      let first = open()
      try first.stop(stop(in: home))
      let second = open()
      try second.letBackIn(AgentApprovalKey(peerKey: Self.ourTool, profileID: home))
      try first.stop(stop(in: work))
      #expect(open().stops.map(\.profileID) == [work])
    }

    @Test func whatTheOtherCopySavedCountsEvenIfThisOneCannotSave() throws {
      let (first, second) = (open(), open())
      try second.stop(stop(in: home))
      vault.fail(writing: .locked)
      #expect(throws: AgentControlProblem.locked) { try first.turnOn(in: home) }
      #expect(first.stops.map(\.profileID) == [home])
    }

    // MARK: - Stops

    @Test func thePermissionOfAStoppedAgentDoesNotCount() throws {
      let store = try used()
      let key = AgentApprovalKey(peerKey: Self.ourTool, profileID: work)
      #expect(store.approvals().map(\.profileID) == [home])
      #expect(store.approval(for: key) == nil)
      #expect(store.approvalsOfStoppedAgents().map(\.key) == [key])
      try store.letBackIn(key)
      #expect(store.approval(for: key) != nil)
      #expect(store.approvalsOfStoppedAgents().isEmpty)
    }

    /// The crawler copies itself to the place of the notes and then matches both stops.
    @Test func aStoppedProgramDoesNotHideBehindTheStopOfAnotherOne() throws {
      let store = open()
      let notes = Self.program(path: "/tmp/notes", code: "aa")
      let crawler = Self.program(path: "/tmp/crawler", code: "bb")
      for program in [notes, crawler] {
        try store.stop(stop(program.peerKey, in: home, digests: program.programDigests))
      }
      let disguised = Self.program(path: "/tmp/notes", code: "bb")
      #expect(store.isStopped(disguised, profileID: home))
      #expect(open().stops.map(\.peerKey) == [notes.peerKey, crawler.peerKey])
      try store.letBackIn(AgentApprovalKey(peerKey: notes.peerKey, profileID: home))
      #expect(open().isStopped(crawler, profileID: home))
      #expect(open().isStopped(disguised, profileID: home))
    }

    @Test func aStoppedToolStaysOutUntilTheUserLetsItBackIn() throws {
      let store = try used()
      let tool = VerifiedAgentPeer(
        peerKey: Self.ourTool, trustTier: .cliWrapper, displayName: "Shaar",
        executablePath: "/tmp/shaar", pid: 1, pidVersion: 1)
      #expect(!store.isStopped(tool, profileID: home))
      try store.stop(stop(in: home))
      try store.turnOff(in: work)
      try store.turnOn(in: work)
      try store.forgetAll()
      #expect(open().isStopped(tool, profileID: work))
      try store.letBackIn(AgentApprovalKey(peerKey: Self.ourTool, profileID: work))
      #expect(!store.isStopped(tool, profileID: work))
      #expect(store.isStopped(tool, profileID: home))
      #expect(!open().isStopped(tool, profileID: work))
    }

    /// First it moves, then it is updated, then it moves again.
    @Test func aStoppedProgramDoesNotEscapeStepByStep() throws {
      let store = open()
      let original = Self.program(path: "/tmp/a", code: "aa")
      try store.stop(stop(original.peerKey, in: home, digests: original.programDigests))
      for (path, code) in [("/tmp/b", "AA"), ("/tmp/b", "bb"), ("/tmp/c", "bb"), ("/tmp/c", "cc")] {
        #expect(open().isStopped(Self.program(path: path, code: code), profileID: home))
      }
      #expect(open().stops.count == 1)
      #expect(!open().isStopped(Self.program(path: "/tmp/other", code: "dd"), profileID: home))
      #expect(!open().isStopped(Self.program(path: "/tmp/a", code: "aa"), profileID: work))
      #expect(!open().isStopped(Self.program(path: nil, code: nil), profileID: home))
      let key = try #require(open().stops.first)
      try store.letBackIn(AgentApprovalKey(peerKey: key.peerKey, profileID: home))
      #expect(!open().isStopped(original, profileID: home))
    }

    @Test func stoppingAProgramAgainKeepsItsEarlierMarks() throws {
      let store = open()
      for path in ["/tmp/a", "/tmp/b"] {
        let program = Self.program(path: path, code: "aa")
        try store.stop(stop(program.peerKey, in: home, digests: program.programDigests))
      }
      #expect(store.stops.count == 1)
      #expect(open().isStopped(Self.program(path: "/tmp/a", code: "bb"), profileID: home))
    }

    @Test func anAppIsRecognizedByItsProvenName() throws {
      let store = open()
      let app = Self.program(path: "/tmp/a", code: "aa", team: "TEAM123456")
      try store.stop(stop(app.peerKey, in: home, digests: app.programDigests))
      #expect(
        store.isStopped(Self.program(path: "/b", code: "bb", team: "TEAM123456"), profileID: home))
      #expect(
        !store.isStopped(Self.program(path: "/c", code: "cc", team: "OTHER12345"), profileID: home))
    }

    @Test func aProgramThatMovesAgainAndAgainDoesNotFillTheEntry() throws {
      let store = open()
      let first = Self.program(path: "/tmp/0", code: "aa")
      try store.stop(stop(first.peerKey, in: home, digests: first.programDigests))
      for number in 1...150 {
        #expect(store.isStopped(Self.program(path: "/tmp/\(number)", code: "aa"), profileID: home))
      }
      #expect(store.stops.map(\.programDigests.count) == [AgentUserStop.maxDigests])
      // The newest place is known, also without the code.
      #expect(store.isStopped(Self.program(path: "/tmp/150", code: "bb"), profileID: home))
    }

    // MARK: - Trust

    /// It is remembered as it was when the user answered, and it opens nothing.
    @Test func theSavedTrustIsOnlyForShowing() throws {
      let store = try used()
      let app = Self.program(path: "/tmp/a", code: "aa", team: "TEAM123456")
      try store.stop(
        AgentUserStop(
          peerKey: app.peerKey, profileID: home, displayName: "Notes",
          trustTier: .verifiedTeamApp, programDigests: app.programDigests))
      let unproven = Self.program(path: "/tmp/a", code: "bb")
      #expect(open().isStopped(unproven, profileID: home))
      #expect(open().stops.map(\.trustTier) == [.cliWrapper, .verifiedTeamApp])
      #expect(open().approvals().map(\.trustTier) == [.cliWrapper])
      let lasting = AgentApproval(
        peerKey: unproven.peerKey, profileID: home, level: .read, lifetime: .always,
        displayName: "Notes", trustTier: .cliWrapper)
      #expect(throws: AgentControlStoreError.onlyForOurTool) { try store.allow(lasting) }
      let saved = try #require(vault.data)
      var entry = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
      var stops = try #require(entry["stops"] as? [[String: Any]])
      #expect(stops[0].removeValue(forKey: "trustTier") != nil)
      entry["stops"] = stops
      vault.data = try JSONSerialization.data(withJSONObject: entry)
      #expect(open().problem == .damaged)
    }

    // MARK: - Texts

    @Test(arguments: unreadable)
    func settingsSaysWhy(problem: AgentControlProblem) {
      #expect(problem.text.contains("AI control is off because"))
      #expect(!problem.text.contains("%@"))
      if case .refused = problem { #expect(problem.text.contains("-25293")) }
    }

    @Test(arguments: [
      "AI control is off because a newer version of Shaar saved its settings. Update Shaar to use it.",
      "AI control is off because this copy of Shaar cannot use the protected Keychain of macOS.",
      "The last change could not be saved. It counts until you quit Shaar. If it still cannot be saved then, AI control is off at the next start.",
      "The change was not saved because another program is using this file: %@. Close other copies of Shaar and try again. If that does not help, delete this file.",
    ])
    func theAppKeepsItsNameInHebrew(key: String) {
      let text = BrowserLocalization.string(key, table: "Settings", language: .hebrew)
      #expect(text.contains("Shaar"))
      #expect(!text.contains("שער"))
    }
  }
#endif
