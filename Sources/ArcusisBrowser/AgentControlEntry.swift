// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import ShaarAgentProtocol

  struct AgentApprovalKey: Hashable, Sendable {
    let peerKey: AgentPeerKey
    let profileID: UUID
  }

  /// What one agent may do in one profile.
  struct AgentApproval: Codable, Equatable, Sendable {
    let peerKey: AgentPeerKey
    let profileID: UUID
    var level: AgentPermissionLevel
    var lifetime: AgentApprovalLifetime
    let displayName: String
    /// See `AgentUserStop.trustTier`.
    let trustTier: AgentTrustTier
    /// See `AgentUserStop.programDigests`.
    var programDigests: [String] = []
    var grantedAt = Date()

    var key: AgentApprovalKey { AgentApprovalKey(peerKey: peerKey, profileID: profileID) }
  }

  /// One thing the user decided. It is applied to what is saved at that moment, so that two copies
  /// of Shaar do not undo what the other one saved.
  enum AgentControlChange: Equatable, Sendable {
    case turnOn(UUID)
    case turnOff(UUID)
    case turnOffEverywhere
    case deleteProfile(UUID)
    case allow(AgentApproval)
    /// Changes a permission that is still there. `nil` leaves this part as it is.
    case edit(
      AgentApprovalKey, level: AgentPermissionLevel? = nil, lifetime: AgentApprovalLifetime? = nil)
    case forget(AgentApprovalKey)
    case forgetAll
    case stop(AgentUserStop)
    /// A stopped program connected with these marks.
    case recognize(AgentApprovalKey, marks: [String])
    case letBackIn(AgentApprovalKey)

    /// Whether the user decided it. The marks of a stopped program are not worth a warning.
    var isDecision: Bool {
      if case .recognize = self { false } else { true }
    }

    /// Such a change counts at once, even if it cannot be saved.
    var onlyTakesAway: Bool {
      switch self {
      case .turnOn, .allow, .edit, .letBackIn: false
      case .turnOff, .turnOffEverywhere, .deleteProfile, .forget, .forgetAll, .stop, .recognize:
        true
      }
    }

    /// The permission that a yes gives or changes.
    var permission: AgentApprovalKey? {
      switch self {
      case .allow(let approval): approval.key
      case .edit(let key, _, _): key
      default: nil
      }
    }

    var allowed: AgentApproval? {
      if case .allow(let approval) = self { approval } else { nil }
    }

    /// Whether this edit gives the agent less than it has. Then it does not wait until it is saved.
    func lowers(_ approval: AgentApproval) -> Bool {
      guard case .edit(approval.key, let level, let lifetime) = self else { return false }
      return level.map { !$0.satisfies(approval.level) } == true
        || (lifetime == .untilQuit && approval.lifetime == .always)
    }

    /// Whether the user, by saying this later, took back a yes that is not saved yet. A stop leaves
    /// a permission as it is, because the permission counts again after `letBackIn`.
    func takesBack(_ yes: Self) -> Bool {
      switch (self, yes) {
      case (.turnOff(let profileID), .turnOn(let other)),
        (.deleteProfile(let profileID), .turnOn(let other)):
        profileID == other
      case (.turnOff(let profileID), .allow), (.turnOff(let profileID), .edit),
        (.deleteProfile(let profileID), .allow), (.deleteProfile(let profileID), .edit):
        profileID == yes.permission?.profileID
      case (.forget(let key), .allow), (.forget(let key), .edit): key == yes.permission
      case (.allow, .allow), (.allow, .edit), (.edit, .allow):
        permission == yes.permission
      // An edit of the level and one of the duration both count.
      case (
        .edit(let key, let level, let lifetime), .edit(let other, let oldLevel, let oldLifetime)
      ):
        key == other && (level != nil || oldLevel == nil)
          && (lifetime != nil || oldLifetime == nil)
      case (.stop(let stop), .letBackIn(let key)):
        stop.peerKey == key.peerKey && stop.profileID == key.profileID
      case (.turnOffEverywhere, .turnOn), (.turnOffEverywhere, .allow), (.turnOffEverywhere, .edit),
        (.forgetAll, .allow), (.forgetAll, .edit):
        true
      default: false
      }
    }
  }

  /// All that Shaar remembers about AI control after it quits.
  struct AgentControlEntry: Codable, Equatable, Sendable {
    /// Goes up with every change of this type. An older Shaar then leaves the entry alone and keeps
    /// AI control off, because it could overlook a stop.
    static let currentVersion = 1

    private(set) var version = Self.currentVersion
    /// Goes up whenever the entry is saved. A lower one means that an old entry was put back.
    private(set) var number = 0
    /// AI control is off in every other profile.
    private(set) var profiles: [Profile] = []
    private(set) var approvals: [AgentApproval] = []
    private(set) var stops: [AgentUserStop] = []
    /// Whether the stops of the plain file were added already. That file is never read again then,
    /// because any program of the user could write a new one.
    private(set) var knowsStopsOfFile = false

    struct Profile: Codable, Equatable, Sendable {
      let id: UUID
      /// The number of the entry that turned AI control on. It changes if it was off meanwhile.
      let turnedOn: Int
    }

    /// No Shaar saves that often. A higher number was not written by Shaar.
    private static let maxNumber = 1_000_000_000

    init() {}

    init(onlyStopsOf entry: Self) {
      number = entry.number
      stops = entry.stops
      knowsStopsOfFile = entry.knowsStopsOfFile
    }

    /// They stay as they are, beside the others. So a stop of the file can neither replace nor
    /// change one that is here already.
    mutating func addStopsOfFile(_ stops: [AgentUserStop]) {
      self.stops += stops
      knowsStopsOfFile = true
    }

    /// Reads all or nothing. What this Shaar does not know must not get lost with the next change.
    init(saved data: Data) throws(AgentControlProblem) {
      struct Version: Decodable { let version: Int }
      let decoder = JSONDecoder()
      guard let version = try? decoder.decode(Version.self, from: data).version else {
        throw .damaged
      }
      guard version <= Self.currentVersion else { throw .newer }
      guard version == Self.currentVersion,
        let entry = try? decoder.decode(Self.self, from: data),
        (0...Self.maxNumber).contains(entry.number),
        let known = try? entry.encoded(), Self.fields(of: known) == Self.fields(of: data)
      else { throw .damaged }
      self = entry
    }

    func encoded() throws -> Data {
      try JSONEncoder().encode(self)
    }

    var isEmpty: Bool { profiles.isEmpty && approvals.isEmpty && stops.isEmpty }

    func isOn(in profileID: UUID) -> Bool {
      turnedOn(in: profileID) != nil
    }

    func turnedOn(in profileID: UUID) -> Int? {
      profiles.first { $0.id == profileID }?.turnedOn
    }

    mutating func countUp() {
      number = min(number + 1, Self.maxNumber)
    }

    private static func fields(of data: Data) -> NSDictionary? {
      try? JSONSerialization.jsonObject(with: data) as? NSDictionary
    }

    mutating func apply(_ change: AgentControlChange) {
      switch change {
      case .turnOn(let profileID):
        if !isOn(in: profileID) { profiles.append(Profile(id: profileID, turnedOn: number + 1)) }
      case .turnOff(let profileID):
        profiles.removeAll { $0.id == profileID }
        approvals.removeAll { $0.profileID == profileID }
      case .turnOffEverywhere:
        profiles = []
        approvals = []
      case .deleteProfile(let profileID):
        apply(.turnOff(profileID))
        stops.removeAll { $0.profileID == profileID }
      case .allow(let approval):
        apply(.forget(approval.key))
        if isOn(in: approval.profileID) { approvals.append(approval) }
      case .edit:
        // The store finds out first whether the permission is still there, and then allows it.
        break
      case .forget(let key):
        approvals.removeAll { $0.key == key }
      case .forgetAll:
        approvals = []
      case .stop(let stop):
        let earlier = stops.filter(stop.covers)
        stops.removeAll(where: stop.covers)
        stops.append(stop.recognizing(earlier: earlier.flatMap(\.programDigests)))
      case .recognize(let key, let marks):
        // Different stops stay different, even if one program now matches both. Otherwise the user
        // would let both back in under one name.
        stops = stops.map { stop in
          stop.covers(peerKey: key.peerKey, programDigests: marks, profileID: key.profileID)
            ? stop.recognizing(now: marks) : stop
        }
      case .letBackIn(let key):
        stops.removeAll { $0.peerKey == key.peerKey && $0.profileID == key.profileID }
      }
    }
  }
#endif
