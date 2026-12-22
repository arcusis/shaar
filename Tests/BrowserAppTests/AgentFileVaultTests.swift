// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @Suite struct AgentFileVaultTests {
    /// A folder of its own that is gone after the test.
    private final class Place {
      let root = URL(fileURLWithPath: "/private/tmp/shaar-file-\(UUID().uuidString.prefix(8))")
      var folder: URL { root.appendingPathComponent("ai-control") }
      var file: URL { folder.appendingPathComponent(AgentFileVault.filename) }
      var vault: AgentFileVault { AgentFileVault(folder: folder) }

      init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
      }

      deinit { try? FileManager.default.removeItem(at: root) }

      func open() -> AgentControlStore { AgentControlStore(vault: vault, channel: .stable) }
    }

    private static let ourTool = AgentPeerKey.pairedGrant(
      grantID: AgentPeerVerifier.sharedCLIBucketID)
    private let home = UUID()

    private func approval(_ lifetime: AgentApprovalLifetime) -> AgentApproval {
      AgentApproval(
        peerKey: Self.ourTool, profileID: home, level: .ask, lifetime: lifetime,
        displayName: "Shaar", trustTier: .cliWrapper)
    }

    private var stop: AgentUserStop {
      AgentUserStop(
        peerKey: Self.ourTool, profileID: home, displayName: "Shaar", trustTier: .cliWrapper)
    }

    @Test func theSwitchAndTheStopsStay() throws {
      let place = try Place()
      let store = place.open()
      #expect(store.problem == nil)
      #expect(!store.isOn(in: home))
      #expect(!FileManager.default.fileExists(atPath: place.folder.path))
      try store.turnOn(in: home)
      try store.stop(stop)
      let next = place.open()
      #expect(next.isOn(in: home))
      #expect(next.stops.map(\.profileID) == [home])
      try next.turnOff(in: home)
      #expect(!place.open().isOn(in: home))
      #expect(place.open().stops.count == 1)
    }

    /// Not even our own tool gets one, and one that somebody wrote into the file does not count.
    @Test func noPermissionStays() throws {
      let place = try Place()
      let store = place.open()
      #expect(!store.keepsPermissions)
      try store.turnOn(in: home)
      #expect(throws: AgentControlStoreError.permissionsEndWithShaar) {
        try store.allow(approval(.always))
      }
      try store.allow(approval(.untilQuit))
      #expect(store.approvals().count == 1)
      #expect(place.open().approvals().isEmpty)

      var entry = AgentControlEntry()
      entry.apply(.turnOn(home))
      entry.apply(.allow(approval(.always)))
      try entry.encoded().write(to: place.file)
      #expect(place.open().problem == .damaged)
      #expect(!place.open().isOn(in: home))
    }

    @Test func onlyTheUserCanReadIt() throws {
      let place = try Place()
      try place.open().turnOn(in: home)
      for (url, mode) in [(place.folder, 0o700), (place.file, 0o600)] {
        var facts = stat()
        #expect(lstat(url.path, &facts) == 0)
        #expect(facts.st_mode & 0o777 == mode_t(mode))
      }
      #expect(
        try FileManager.default.contentsOfDirectory(atPath: place.folder.path)
          .sorted() == [AgentFileVault.filename, AgentFileVault.lockName])
    }

    /// Half a file from a crash, and what an interrupted save left behind.
    @Test func halfAFileIsNotAnEmptyOne() throws {
      let place = try Place()
      try place.open().turnOn(in: home)
      try place.open().stop(stop)
      let whole = try Data(contentsOf: place.file)
      try Data("half".utf8).write(to: place.folder.appendingPathComponent("control.json.new"))
      try place.open().turnOff(in: home)
      #expect(place.open().stops.count == 1)

      for damaged in [Data(), whole.prefix(whole.count / 2)] {
        try damaged.write(to: place.file)
        let store = place.open()
        #expect(store.problem == .damaged)
        #expect(!store.isOn(in: home))
        #expect(throws: AgentControlProblem.damaged) { try store.turnOn(in: home) }
        #expect(try Data(contentsOf: place.file) == damaged)
      }
    }

    private enum Planted: CaseIterable { case link, pipe, secondName, huge }

    /// What it leads to is neither read nor changed, and starting again is the way out.
    @Test(arguments: Planted.allCases)
    private func somethingElseInItsPlaceTurnsEverythingOff(planted: Planted) throws {
      let place = try Place()
      try place.open().turnOn(in: home)
      let good = try Data(contentsOf: place.file)
      let other = place.root.appendingPathComponent("other")
      try good.write(to: other)
      #expect(unlink(place.file.path) == 0)
      switch planted {
      case .link: #expect(symlink(other.path, place.file.path) == 0)
      case .pipe: #expect(mkfifo(place.file.path, 0o600) == 0)
      case .secondName: #expect(link(other.path, place.file.path) == 0)
      case .huge: try (good + Data(repeating: 0x20, count: 1024 * 1024)).write(to: place.file)
      }
      let store = place.open()
      #expect(store.problem == .damaged)
      #expect(!store.isOn(in: home))
      try store.startAgain()
      try store.turnOn(in: home)
      #expect(place.open().isOn(in: home))
      #expect(try Data(contentsOf: other) == good)
    }

    @Test func aFileThatCannotBeReachedIsNotAnEmptyOne() throws {
      let place = try Place()
      let store = place.open()
      try store.turnOn(in: home)
      try store.stop(stop)
      #expect(chmod(place.root.path, 0) == 0)
      defer { chmod(place.root.path, 0o700) }
      store.reload()
      for store in [store, place.open()] {
        #expect(store.problem == .refused(code: Int(EACCES)))
        #expect(!store.isOn(in: home))
      }
      #expect(chmod(place.root.path, 0o700) == 0)
      store.reload()
      #expect(store.isOn(in: home))
      #expect(store.stops.count == 1)
    }

    /// An empty folder in the place of the file is removed. Shaar deletes nothing of the user.
    @Test func startingAgainSaysWhatIsInTheWay() throws {
      let place = try Place()
      try FileManager.default.createDirectory(at: place.file, withIntermediateDirectories: true)
      let inside = place.file.appendingPathComponent("letter")
      try Data("letter".utf8).write(to: inside)
      let store = place.open()
      #expect(store.problem == .damaged)
      let inTheWay = AgentControlProblem.inTheWay(place.file.path)
      #expect(throws: inTheWay) { try store.startAgain() }
      #expect(store.problem == inTheWay)
      #expect(inTheWay.text.contains(place.file.path))
      #expect(try Data(contentsOf: inside) == Data("letter".utf8))
      try FileManager.default.removeItem(at: inside)
      try store.startAgain()
      #expect(store.problem == nil)
      try store.turnOn(in: home)
      #expect(place.open().isOn(in: home))
    }

    // MARK: - From the file to the Keychain

    /// Only the stops come along, and only once.
    @Test func theKeychainTakesOverTheStopsOfTheFile() throws {
      let place = try Place()
      let file = place.open()
      try file.turnOn(in: home)
      try file.stop(stop)
      let keychain = AgentTestVault()
      func open() -> AgentControlStore {
        AgentControlStore(vault: keychain, channel: .stable, earlierPlace: place.vault)
      }
      // While the Keychain is locked, the file stays.
      keychain.fail(reading: .locked)
      #expect(open().problem == .locked)
      keychain.fail(writing: .locked)
      #expect(open().stops.count == 1)
      #expect(FileManager.default.fileExists(atPath: place.file.path))
      keychain.fail()
      let store = open()
      #expect(store.stops.map(\.profileID) == [home])
      #expect(!store.isOn(in: home))
      #expect(!FileManager.default.fileExists(atPath: place.file.path))
      try store.letBackIn(AgentApprovalKey(peerKey: Self.ourTool, profileID: home))
      #expect(open().stops.isEmpty)
      // A build that uses the file again starts with everything off.
      #expect(!place.open().isOn(in: home))
      #expect(place.open().problem == nil)
    }

    /// The notes and the crawler share a mark, because the crawler was at the place of the notes.
    @Test func theStopsOfTheFileStayApart() throws {
      let place = try Place()
      let stops = [["notes", "place"], ["crawler", "place"]].map { marks in
        AgentUserStop(
          peerKey: .pairedGrant(grantID: UUID()), profileID: home, displayName: marks[0],
          trustTier: .adHocOrUnsigned,
          programDigests: marks)
      }
      var entry = AgentControlEntry()
      entry.addStopsOfFile(stops)
      try place.vault.write(entry.encoded(), replacingEntry: false)
      let store = AgentControlStore(
        vault: AgentTestVault(), channel: .stable, earlierPlace: place.vault)
      #expect(store.stops.map(\.programDigests) == stops.map(\.programDigests))
    }

    /// Any program of the user can write a new file. It must not get at the entry in the Keychain.
    @Test(arguments: [true, false])
    func afterTheChangeNothingInTheFileCounts(isDamaged: Bool) throws {
      let place = try Place()
      let keychain = AgentTestVault()
      func open() -> AgentControlStore {
        AgentControlStore(vault: keychain, channel: .stable, earlierPlace: place.vault)
      }
      let store = open()
      try store.turnOn(in: home)
      let real = AgentUserStop(
        peerKey: Self.ourTool, profileID: home, displayName: "Crawler", trustTier: .adHocOrUnsigned,
        programDigests: ["mark"])
      try store.stop(real)
      var planted = AgentControlEntry()
      planted.apply(
        .stop(
          AgentUserStop(
            peerKey: Self.ourTool, profileID: home, displayName: "Helper", trustTier: .cliWrapper,
            programDigests: ["mark"] + (0..<100).map(String.init))))
      try FileManager.default.createDirectory(at: place.folder, withIntermediateDirectories: true)
      try (isDamaged ? Data("{".utf8) : planted.encoded()).write(to: place.file)
      store.reload()
      for store in [store, open()] {
        #expect(store.problem == nil)
        #expect(store.isOn(in: home))
        #expect(store.stops.map(\.displayName) == ["Crawler"])
        #expect(store.stops.map(\.programDigests) == [["mark"]])
      }
    }

    /// Nobody knows which stops were in it. So this is not passed over in silence.
    @Test func aDamagedFileIsNotTakenForAFileWithoutStops() throws {
      let place = try Place()
      try place.open().turnOn(in: home)
      try Data("{".utf8).write(to: place.file)
      let keychain = AgentTestVault()
      let store = AgentControlStore(
        vault: keychain, channel: .stable, earlierPlace: place.vault)
      #expect(store.problem == .damaged)
      #expect(throws: AgentControlProblem.damaged) { try store.turnOn(in: home) }
      try store.startAgain()
      #expect(store.problem == nil)
      #expect(!FileManager.default.fileExists(atPath: place.file.path))
      // That was the only time the file is asked.
      try Data("{".utf8).write(to: place.file)
      store.reload()
      #expect(store.problem == nil)
    }

    @Test func aFolderBehindALinkIsRefused() throws {
      let place = try Place()
      let real = place.root.appendingPathComponent("real")
      try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
      try FileManager.default.createSymbolicLink(at: place.folder, withDestinationURL: real)
      let store = place.open()
      #expect(store.problem == .refused(code: Int(EIO)))
      #expect(throws: AgentControlProblem.self) { try store.turnOn(in: home) }
      #expect(try FileManager.default.contentsOfDirectory(atPath: real.path).isEmpty)
    }

    @Test func aFileThatCannotBeWrittenStaysAsItIs() throws {
      let place = try Place()
      let store = place.open()
      try store.turnOn(in: home)
      let before = try Data(contentsOf: place.file)
      #expect(throws: AgentControlProblem.refused(code: Int(EEXIST))) {
        try place.vault.write(Data(), replacingEntry: false)
      }
      let draft = place.folder.appendingPathComponent("control.json.new")
      try FileManager.default.createDirectory(
        at: draft.appendingPathComponent("in the way"), withIntermediateDirectories: true)
      #expect(throws: AgentControlProblem.self) { try store.stop(stop) }
      #expect(store.stops.count == 1)
      #expect(try Data(contentsOf: place.file) == before)
      try FileManager.default.removeItem(at: draft)
      store.reload()
      #expect(place.open().stops.count == 1)
    }
  }
#endif
