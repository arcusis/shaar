// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol
  import Synchronization

  enum AgentControlStoreError: Error, Equatable {
    /// Only our own tool can get a permission that stays after Shaar quits.
    case onlyForOurTool
    /// What is saved could be changed by another program.
    case permissionsEndWithShaar
    case profileIsOff
    /// The user said something else before this could be saved.
    case takenBack
    /// The permission to change ended meanwhile, for example in another copy of Shaar.
    case permissionIsGone
  }

  /// In which profiles AI control is on, what agents may do there, and which ones the user stopped.
  ///
  /// If what is saved cannot be read, AI control is off everywhere and the entry stays as it is.
  final class AgentControlStore: Sendable {
    private struct Memory {
      var problem: AgentControlProblem?
      var entry = AgentControlEntry()
      var untilQuit: [AgentApproval] = []
      /// Changes that count already, in the order in which the user made them.
      var unsaved: [AgentControlChange] = []
      /// What the user allowed and what is not saved yet. A later no removes it here.
      var waiting: [UUID: AgentControlChange] = [:]
      /// What this copy of Shaar wrote last, and what the user took away with it.
      var lastWrite: (entry: AgentControlEntry, changes: [AgentControlChange])?
      /// Whether the last no was saved without the lock, so that another copy could have written
      /// over it since.
      var wasWithoutLock = false
      /// Whether this copy of Shaar left or found a mark that something was not saved.
      var hasMark = false

      /// Also `true` if nobody has looked yet whether it is really saved.
      var hasUnsavedDecision: Bool { wasWithoutLock || unsaved.contains(where: \.isDecision) }

      func isOn(in profileID: UUID) -> Bool {
        turnedOn(in: profileID) != nil
      }

      func turnedOn(in profileID: UUID) -> Int? {
        problem == nil ? entry.turnedOn(in: profileID) : nil
      }

      /// A permission until Shaar quits ends when its profile was off meanwhile.
      mutating func accept(_ new: AgentControlEntry) {
        let old = entry
        entry = new
        untilQuit.removeAll {
          new.turnedOn(in: $0.profileID) != old.turnedOn(in: $0.profileID)
        }
      }

      func hasHigher(than approval: AgentApproval) -> Bool {
        (entry.approvals + untilQuit).contains {
          $0.key == approval.key && !approval.level.satisfies($0.level)
        }
      }

      func isStopped(_ approval: AgentApproval) -> Bool {
        entry.stops.contains { $0.covers(approval) }
      }

      /// What an edit makes of a permission as it is now. The one of a stopped agent does not count.
      func edited(
        _ key: AgentApprovalKey, _ level: AgentPermissionLevel?, _ lifetime: AgentApprovalLifetime?
      ) throws -> AgentApproval {
        guard var approval = (entry.approvals + untilQuit).first(where: { $0.key == key }),
          !isStopped(approval)
        else {
          throw AgentControlStoreError.permissionIsGone
        }
        approval.level = level ?? approval.level
        approval.lifetime = lifetime ?? approval.lifetime
        return approval
      }

      /// The user says no now.
      mutating func say(no: AgentControlChange) {
        waiting = waiting.filter { !no.takesBack($0.value) }
        takeAway(no)
      }

      /// The user says yes now. It counts only once it is saved. A lower permission is also a no:
      /// the higher one ends at once.
      mutating func say(yes: AgentControlChange) -> UUID {
        if case .allow(let approval) = yes, hasHigher(than: approval) {
          takeAway(.forget(approval.key))
        }
        waiting = waiting.filter { !yes.takesBack($0.value) }
        let id = UUID()
        waiting[id] = yes
        return id
      }

      /// It counts at once, whatever becomes of saving it.
      mutating func takeAway(_ change: AgentControlChange) {
        var entry = entry
        entry.apply(change)
        accept(entry)
        if !unsaved.contains(change) { unsaved.append(change) }
        switch change {
        case .forget(let key): untilQuit.removeAll { $0.key == key }
        case .forgetAll: untilQuit = []
        default: break
        }
      }
    }

    private let vault: any AgentControlVault
    private let earlierPlace: (any AgentEarlierControlPlace)?
    private let ourTool: AgentPeerKey
    /// Held only for a moment, so that every question is answered at once.
    private let memory = Mutex(Memory())
    /// Changes come one after the other, also while one waits for another copy of Shaar.
    private let turn = Mutex(())

    init(
      vault: any AgentControlVault, channel: AgentReleaseChannel,
      earlierPlace: (any AgentEarlierControlPlace)? = nil
    ) {
      self.vault = vault
      self.earlierPlace = earlierPlace
      ourTool = .pairedGrant(grantID: AgentPeerVerifier.cliBucketID(for: channel))
      if vault.hasMark {
        memory.withLock { ($0.hasMark, $0.unsaved) = (true, [.turnOffEverywhere]) }
      }
      reload()
    }

    /// Whether the user may choose "always" at all.
    var keepsPermissions: Bool { vault.keepsPermissions }
    var problem: AgentControlProblem? { memory.withLock(\.problem) }
    var hasUnsavedChanges: Bool { memory.withLock(\.hasUnsavedDecision) }

    /// Reads the entry again and saves what could not be saved before.
    func reload() {
      turn.withLock { _ in try? save() }
    }

    /// Replaces a damaged entry. Call this only if the user asked for it: the saved stops are lost
    /// with it. AI control is off afterwards.
    func startAgain() throws {
      try turn.withLock { _ in
        do {
          try save()
        } catch AgentControlProblem.damaged {
          let lock = try vault.lock()
          defer { try? lock.close() }
          try memory.withLock { try replaceEntryIfStillDamaged(in: &$0) }
        }
      }
    }

    /// Another copy of Shaar could have started again before the lock was free.
    private func replaceEntryIfStillDamaged(in memory: inout Memory) throws {
      do {
        _ = try finish(nil, in: &memory, mayWrite: true)
      } catch AgentControlProblem.damaged {
        try replaceDamagedEntry(in: &memory)
      }
    }

    private func replaceDamagedEntry(in memory: inout Memory) throws {
      var entry = AgentControlEntry(onlyStopsOf: memory.entry)
      entry.countUp()
      if earlierPlace != nil { entry.addStopsOfFile([]) }
      do {
        try vault.write(entry.encoded(), replacingEntry: !isEmpty)
      } catch let problem as AgentControlProblem {
        memory.problem = problem
        throw problem
      }
      try? earlierPlace?.remove()
      memory = Memory(entry: entry, waiting: memory.waiting, hasMark: memory.hasMark)
      try removeMark(in: &memory)
    }

    private var isEmpty: Bool {
      do { return try vault.read() == nil } catch { return false }
    }

    // MARK: - Profiles

    func isOn(in profileID: UUID) -> Bool {
      memory.withLock { $0.isOn(in: profileID) }
    }

    func turnOn(in profileID: UUID) throws {
      try change(.turnOn(profileID))
    }

    /// Also takes back all permissions in this profile. It is off even if this fails.
    func turnOff(in profileID: UUID) throws {
      try change(.turnOff(profileID))
    }

    func deleteProfile(_ profileID: UUID) throws {
      try change(.deleteProfile(profileID))
    }

    // MARK: - Permissions

    /// What counts now. The permission of a stopped agent is not among them.
    func approvals() -> [AgentApproval] {
      approvals(ofStoppedAgents: false)
    }

    /// For Settings: what counts again once the user lets the agent back in.
    func approvalsOfStoppedAgents() -> [AgentApproval] {
      approvals(ofStoppedAgents: true)
    }

    func approval(for key: AgentApprovalKey) -> AgentApproval? {
      approvals().first { $0.key == key }
    }

    private func approvals(ofStoppedAgents wantsStopped: Bool) -> [AgentApproval] {
      memory.withLock { memory in
        (memory.entry.approvals + memory.untilQuit).filter { approval in
          memory.isStopped(approval) == wantsStopped && memory.isOn(in: approval.profileID)
            && !memory.waiting.values.contains { $0.lowers(approval) }
        }
      }
    }

    /// Replaces an earlier permission of the same agent in the same profile.
    func allow(_ approval: AgentApproval) throws {
      let lasts = approval.lifetime == .always
      if lasts { try requireMayStay(approval.peerKey) }
      try inTurn(.allow(approval)) { try allowInTurn(approval, lasts: lasts, id: $0) }
    }

    /// Changes a permission as it is saved now. One that ended meanwhile does not come back.
    func edit(
      _ key: AgentApprovalKey, level: AgentPermissionLevel? = nil,
      lifetime: AgentApprovalLifetime? = nil
    ) throws {
      if lifetime == .always { try requireMayStay(key.peerKey) }
      let edit = AgentControlChange.edit(key, level: level, lifetime: lifetime)
      do {
        try change(edit)
      } catch let problem as AgentControlProblem {
        // Less is also a no. It counts even if it cannot be saved.
        if approvals().contains(where: edit.lowers) { try? forget(key) }
        throw problem
      }
    }

    private func requireMayStay(_ agent: AgentPeerKey) throws {
      guard agent == ourTool else { throw AgentControlStoreError.onlyForOurTool }
      guard keepsPermissions else { throw AgentControlStoreError.permissionsEndWithShaar }
    }

    private func allowInTurn(_ approval: AgentApproval, lasts: Bool, id: UUID) throws {
      let turnedOn = try memory.withLock { memory in
        try Self.requireWaiting(id, in: memory)
        guard let turnedOn = memory.turnedOn(in: approval.profileID) else {
          throw AgentControlStoreError.profileIsOff
        }
        // Another copy of Shaar could have saved a higher permission meanwhile.
        if !lasts || memory.hasHigher(than: approval) { memory.takeAway(.forget(approval.key)) }
        return turnedOn
      }
      try save(yes: lasts ? id : nil)
      try memory.withLock { memory in
        try Self.requireWaiting(id, in: memory)
        // Somebody could have turned the profile off a moment ago, also in another copy of Shaar.
        guard memory.turnedOn(in: approval.profileID) == turnedOn else {
          throw AgentControlStoreError.profileIsOff
        }
        if !lasts { memory.untilQuit.append(approval) }
      }
    }

    func forget(_ key: AgentApprovalKey) throws {
      try change(.forget(key))
    }

    func forgetAll() throws {
      try change(.forgetAll)
    }

    // MARK: - Stopped by the user

    var stops: [AgentUserStop] { memory.withLock(\.entry.stops) }

    /// The permission stays, but counts only after `letBackIn`. The agent is stopped even if this
    /// fails. If it still cannot be saved when Shaar quits, everything is off at the next start.
    func stop(_ stop: AgentUserStop) throws {
      try change(.stop(stop))
    }

    /// Call this only for something the user did in Settings.
    func letBackIn(_ key: AgentApprovalKey) throws {
      try change(.letBackIn(key))
    }

    /// A stopped program that moved is recognized by its code, and one that was updated by its
    /// place. The new mark is remembered, so doing one after the other does not help it either.
    func isStopped(_ peer: VerifiedAgentPeer, profileID: UUID) -> Bool {
      let marks = peer.programDigests
      let stops = stops.filter { $0.covers(peer, profileID: profileID) }
      if stops.contains(where: { !Set(marks).isSubset(of: $0.programDigests) }) {
        let key = AgentApprovalKey(peerKey: peer.peerKey, profileID: profileID)
        let change = AgentControlChange.recognize(key, marks: marks)
        memory.withLock { $0.takeAway(change) }
        // If this cannot be saved at once, the next change saves it. The program would otherwise
        // decide how long the user waits.
        _ = turn.withLockIfAvailable { _ in try? save(patience: .zero) }
      }
      return !stops.isEmpty
    }

    // MARK: - Saving

    /// A no counts at once, a yes once it is saved.
    private func change(_ change: AgentControlChange) throws {
      if change.onlyTakesAway {
        memory.withLock { $0.say(no: change) }
        try turn.withLock { _ in try save() }
      } else {
        try inTurn(change) { id in
          try save(yes: id)
          try memory.withLock { try Self.requireWaiting(id, in: $0) }
        }
      }
    }

    private func inTurn(_ yes: AgentControlChange, _ body: (UUID) throws -> Void) throws {
      let id = memory.withLock { $0.say(yes: yes) }
      defer { memory.withLock { _ = $0.waiting.removeValue(forKey: id) } }
      try turn.withLock { _ in try body(id) }
    }

    private static func requireWaiting(_ id: UUID, in memory: Memory) throws {
      guard memory.waiting[id] != nil else { throw AgentControlStoreError.takenBack }
    }

    private func isWaiting(_ yes: UUID?) -> Bool {
      memory.withLock { memory in yes.flatMap { memory.waiting[$0] } != nil }
    }

    /// Saves every no that is not saved yet, and one yes if the user did not take it back. Waits
    /// for other copies of Shaar. Call this only in turn.
    private func save(yes: UUID? = nil, patience: Duration = .milliseconds(500)) throws {
      // A no that was never saved comes before the next yes.
      if isWaiting(yes), memory.withLock({ $0.hasMark || $0.hasUnsavedDecision }) { try save() }
      do {
        // Another copy that has the lock could still write over what was saved without it.
        let isDone = try memory.withLock {
          try !$0.wasWithoutLock && finish(yes, in: &$0, mayWrite: false)
        }
        if isDone { return }
        let lock = Result { () throws(AgentControlProblem) in try vault.lock(patience: patience) }
        defer { try? lock.get().close() }
        // Another program could hold the lock so that a no is not saved. So a no does without it,
        // but only when the user says it, and not each time an agent asks.
        let mayDoWithout = !isWaiting(yes) && hasUnsavedChanges && patience > .zero
        if !mayDoWithout { _ = try lock.get() }
        try memory.withLock { memory in
          // Another copy of Shaar could have saved something before the lock was free.
          _ = try finish(yes, in: &memory, mayWrite: true)
          guard case .failure = lock else { return }
          // The next look at the entry shows whether it is still there. Until then Settings says
          // that it could not be saved, and everything is off if Shaar quits.
          memory.wasWithoutLock = true
          leaveMark(in: &memory)
        }
      } catch {
        memory.withLock { leaveMark(in: &$0) }
        throw error
      }
    }

    /// `false` if something has to be written first.
    private func finish(
      _ yes: UUID?, in memory: inout Memory, mayWrite: Bool
    ) throws -> Bool {
      var change = yes.flatMap { memory.waiting[$0] }
      var (saved, entry) = try next(in: &memory)
      if case .edit(let key, let level, let lifetime) = change {
        change = .allow(try memory.edited(key, level, lifetime))
      }
      let allowed = change?.allowed
      if let allowed, allowed.lifetime == .untilQuit {
        entry.apply(.forget(allowed.key))
      } else if let change {
        entry.apply(change)
      }
      if saved == nil ? !entry.isEmpty : entry != saved {
        guard mayWrite else { return false }
        entry.countUp()
        if earlierPlace != nil { entry.addStopsOfFile([]) }
        try vault.write(entry.encoded(), replacingEntry: saved != nil)
        memory.lastWrite = (entry, memory.unsaved)
      }
      memory.accept(entry)
      memory.unsaved = []
      memory.wasWithoutLock = false
      try? earlierPlace?.remove()
      if let allowed {
        memory.untilQuit.removeAll { $0.key == allowed.key }
        if allowed.lifetime == .untilQuit { memory.untilQuit.append(allowed) }
      }
      try removeMark(in: &memory)
      return true
    }

    /// If Shaar quits now, nobody knows what the user said. Everything is off then.
    private func leaveMark(in memory: inout Memory) {
      guard memory.hasUnsavedDecision else { return }
      vault.mark()
      memory.hasMark = true
    }

    private func removeMark(in memory: inout Memory) throws {
      guard memory.hasMark else { return }
      do {
        try vault.removeMark()
        memory.hasMark = false
      } catch {
        memory.problem = error
        throw error
      }
    }

    /// What is saved now, and what should be.
    private func next(
      in memory: inout Memory
    ) throws(AgentControlProblem) -> (saved: AgentControlEntry?, entry: AgentControlEntry) {
      do {
        let saved = try read(notOlderThan: memory.entry)
        // The same number with other content: another copy of Shaar wrote over what this one saved.
        // Without the lock that can be true of a later number as well.
        if let saved, let last = memory.lastWrite, saved != last.entry,
          memory.wasWithoutLock || saved.number == last.entry.number
        {
          memory.unsaved = last.changes + memory.unsaved
          memory.lastWrite = nil
        }
        // If the entry was deleted while Shaar runs, only the stops come back.
        var entry = saved ?? AgentControlEntry(onlyStopsOf: memory.entry)
        for change in memory.unsaved { entry.apply(change) }
        memory.accept(entry)
        if !entry.knowsStopsOfFile, let stops = try earlierPlace?.stops() {
          entry.addStopsOfFile(stops)
          memory.accept(entry)
        }
        memory.problem = nil
        return (saved, entry)
      } catch {
        memory.problem = error
        throw error
      }
    }

    private func read(
      notOlderThan known: AgentControlEntry
    ) throws(AgentControlProblem) -> AgentControlEntry? {
      guard let data = try vault.read() else { return nil }
      let entry = try AgentControlEntry(saved: data)
      let mayLast = entry.approvals.allSatisfy {
        keepsPermissions && $0.lifetime == .always && $0.peerKey == ourTool
      }
      guard mayLast, entry.number >= known.number else { throw .damaged }
      return entry
    }
  }
#endif
