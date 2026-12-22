// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import ShaarAgentProtocol
  import Testing

  @testable import ArcusisBrowser

  @Suite struct AgentActivityLogTests {
    /// A folder of its own that is gone after the test.
    private final class Place {
      let root: URL
      let folder: URL
      private(set) var log: AgentActivityLog

      init(maxFileBytes: Int = 64 * 1024) throws {
        root = URL(fileURLWithPath: "/private/tmp/shaar-log-\(UUID().uuidString.prefix(8))")
        folder = root.appendingPathComponent("ai-control")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        log = AgentActivityLog(folder: folder, maxFileBytes: maxFileBytes)
      }

      deinit { try? FileManager.default.removeItem(at: root) }

      subscript(name: String) -> URL { folder.appendingPathComponent(name) }

      func text() throws -> String {
        try [AgentActivityLog.olderFilename, AgentActivityLog.filename].map {
          FileManager.default.fileExists(atPath: self[$0].path)
            ? try String(contentsOf: self[$0], encoding: .utf8) : ""
        }.joined()
      }
    }

    private static func record(
      _ action: String = "open", profile: UUID? = nil, site: String? = "example.test",
      error: AgentErrorCode? = nil, trust: AgentTrustTier = .verifiedTeamApp
    ) -> AgentActivityRecord {
      AgentActivityRecord(
        timestamp: Date(timeIntervalSince1970: 1_700_000_000), agentID: "agent",
        agentDisplayName: "Example", trustTier: trust, profileID: profile, action: action,
        originHost: site,
        outcome: error == nil ? .allowed : .blocked, errorCode: error, durationMs: 3)
    }

    @Test func everyActionIsKeptInItsOrder() throws {
      let place = try Place()
      let (one, two) = (UUID(), UUID())
      let written = [("open", one), ("click", two), ("read", one)].map {
        Self.record($0.0, profile: $0.1)
      }
      for record in written { try place.log.append(record) }
      #expect(try place.log.records() == written)
      #expect(try place.log.records(profileID: one) == [written[0], written[2]])
      #expect(try place.log.records(limit: 2) == Array(written.suffix(2)))
      #expect(try place.log.records(limit: 0).isEmpty)
      // Another Shaar later reads the same.
      #expect(try AgentActivityLog(folder: place.folder).records() == written)
    }

    @Test func theTrustOfThatTimeIsKept() throws {
      let place = try Place()
      let tiers = [AgentTrustTier.verifiedTeamApp, .adHocOrUnsigned, .cliWrapper]
      for tier in tiers { try place.log.append(Self.record(trust: tier)) }
      #expect(try place.log.records().map(\.trustTier) == tiers)
    }

    @Test func onlyTheUserCanReadIt() throws {
      let place = try Place()
      try place.log.append(Self.record())
      #expect(chmod(place[AgentActivityLog.filename].path, 0o644) == 0)
      try place.log.append(Self.record())
      for (url, mode) in [(place.folder, 0o700), (place[AgentActivityLog.filename], 0o600)] {
        var facts = stat()
        #expect(lstat(url.path, &facts) == 0)
        #expect(facts.st_mode & 0o777 == mode_t(mode))
      }
    }

    @Test func theOlderHalfIsDropped() throws {
      let place = try Place(maxFileBytes: 1_000)
      let written = (0..<40).map { Self.record("action\($0)") }
      for record in written { try place.log.append(record) }
      let kept = try place.log.records()
      #expect(kept.count < 20 && kept.count >= 4)
      #expect(kept == Array(written.suffix(kept.count)))
      for name in [AgentActivityLog.filename, AgentActivityLog.olderFilename] {
        #expect(try Data(contentsOf: place[name]).count <= 1_000)
      }
    }

    // MARK: - What is not written

    @Test(arguments: [
      ("https://user:word@mail.example.test/reset?token=abc#part", "mail.example.test"),
      ("mail.example.test/reset?token=abc", "mail.example.test"),
      ("http://localhost:3000/abc", "localhost:3000"),
      ("file:///private/somebody/abc.pdf", nil),
      ("data:text/html,abc", nil),
      ("", nil),
    ])
    func onlyTheSiteIsKept(address: String, site: String?) throws {
      let place = try Place()
      try place.log.append(Self.record(site: address))
      #expect(try place.log.records().map(\.originHost) == [site])
      let text = try place.text()
      for secret in ["abc", "word", "token", "reset", "somebody"] {
        #expect(!text.contains(secret))
      }
    }

    @Test(arguments: [AgentErrorCode.profileDisabled, .privateWindowRefused, .profileNotFound])
    func aProfileThatIsOffAndAPrivateWindowAreNotNamed(error: AgentErrorCode) throws {
      let place = try Place()
      let profile = UUID()
      try place.log.append(Self.record(profile: profile, error: error))
      let text = try place.text()
      #expect(!text.contains(profile.uuidString))
      #expect(!text.contains("example.test"))
      #expect(error == .profileNotFound || !text.contains(error.rawValue))
      #expect(try place.log.records().map(\.errorCode) == [.profileNotFound])
    }

    // MARK: - Removing

    @Test func theHistoryOfAProfileGoesFromBothFiles() throws {
      let place = try Place(maxFileBytes: 2_000)
      let (gone, stays) = (UUID(), UUID())
      for number in 0..<12 {
        try place.log.append(Self.record(profile: number.isMultiple(of: 2) ? gone : stays))
      }
      #expect(FileManager.default.fileExists(atPath: place[AgentActivityLog.olderFilename].path))
      let others = try place.log.records(profileID: stays)
      // What an interrupted attempt left behind is no obstacle.
      try Data("half".utf8).write(to: place["activity.1.jsonl.new"])
      try place.log.remove(profileID: gone)
      #expect(try place.log.records() == others)
      #expect(try !place.text().contains(gone.uuidString))
      #expect(!FileManager.default.fileExists(atPath: place["activity.1.jsonl.new"].path))
      try Data(gone.uuidString.utf8).write(to: place["activity.1.jsonl.new"])
      try place.log.remove(profileID: gone)
      #expect(!FileManager.default.fileExists(atPath: place["activity.1.jsonl.new"].path))
      try place.log.append(Self.record("after", profile: stays))
      #expect(try place.log.records().last?.action == "after")
    }

    /// Half a line, and one of a newer Shaar with a result this one does not know.
    @Test func aLineThatCannotBeReadGoesWithTheHistoryOfAnyProfile() throws {
      let place = try Place()
      let (one, other) = (UUID(), UUID())
      try place.log.append(Self.record("kept", profile: other))
      let file = place[AgentActivityLog.filename]
      let line = try String(contentsOf: file, encoding: .utf8)
      let newer = line.replacing(#""allowed""#, with: #""postponed""#)
      try Data((line + newer + line.dropLast(8) + "\n").utf8).write(to: file)
      try place.log.remove(profileID: one)
      #expect(try String(contentsOf: file, encoding: .utf8) == line)
    }

    /// Not even a folder that cannot be opened looks like an empty log.
    @Test func aLogThatCannotBeReachedIsNotAnEmptyOne() throws {
      let place = try Place()
      try place.log.append(Self.record())
      #expect(chmod(place.root.path, 0) == 0)
      defer { chmod(place.root.path, 0o700) }
      #expect(throws: AgentPrivateFolderError.failed(errno: EACCES)) { try place.log.records() }
      #expect(throws: AgentPrivateFolderError.failed(errno: EACCES)) { try place.log.clear() }
    }

    @Test func clearingLeavesNothing() throws {
      let place = try Place(maxFileBytes: 600)
      for _ in 0..<6 { try place.log.append(Self.record()) }
      try Data("half".utf8).write(to: place["activity.1.jsonl.new"])
      try place.log.clear()
      #expect(try FileManager.default.contentsOfDirectory(atPath: place.folder.path).isEmpty)
      #expect(try place.log.records().isEmpty)
    }

    @Test func lookingAtItCreatesNothing() throws {
      let place = try Place()
      #expect(try place.log.records().isEmpty)
      try place.log.remove(profileID: UUID())
      try place.log.clear()
      #expect(!FileManager.default.fileExists(atPath: place.folder.path))
    }

    // MARK: - What can go wrong

    @Test func halfALineSpoilsNoOther() throws {
      let place = try Place()
      try place.log.append(Self.record("before"))
      let file = try FileHandle(forWritingTo: place[AgentActivityLog.filename])
      try file.seekToEnd()
      try file.write(contentsOf: Data(#"{"id":"cut o"#.utf8))
      try file.close()
      #expect(try place.log.records().map(\.action) == ["before"])
      try place.log.append(Self.record("after"))
      #expect(try place.log.records().map(\.action) == ["before", "after"])
    }

    private enum Planted: CaseIterable { case link, pipe, secondName, huge }

    /// The file it leads to is neither read nor changed, and clearing the log is the way out.
    @Test(arguments: Planted.allCases)
    private func somethingElseInThePlaceOfTheLogIsRefused(planted: Planted) throws {
      let place = try Place(maxFileBytes: 1_000)
      try place.log.append(Self.record())
      try place.log.clear()
      let file = place[AgentActivityLog.filename].path
      let other = place.root.appendingPathComponent("other").path
      try Data("other".utf8).write(to: URL(fileURLWithPath: other))
      switch planted {
      case .link: #expect(symlink(other, file) == 0)
      case .pipe: #expect(mkfifo(file, 0o600) == 0)
      case .secondName: #expect(link(other, file) == 0)
      case .huge: try Data(count: 4_001).write(to: URL(fileURLWithPath: file))
      }
      #expect(throws: AgentPrivateFolderError.unsafeFile) { try place.log.append(Self.record()) }
      #expect(throws: AgentPrivateFolderError.unsafeFile) { try place.log.records() }
      #expect(throws: AgentPrivateFolderError.unsafeFile) {
        try place.log.remove(profileID: UUID())
      }
      try place.log.clear()
      try place.log.append(Self.record())
      #expect(try place.log.records().count == 1)
      #expect(try Data(contentsOf: URL(fileURLWithPath: other)) == Data("other".utf8))
    }

    @Test func aFolderBehindALinkIsRefused() throws {
      let place = try Place()
      let real = place.root.appendingPathComponent("real")
      try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
      try FileManager.default.createSymbolicLink(at: place.folder, withDestinationURL: real)
      #expect(throws: AgentControlPlaceError.self) { try place.log.append(Self.record()) }
      #expect(throws: AgentControlPlaceError.self) { try place.log.records() }
      #expect(try FileManager.default.contentsOfDirectory(atPath: real.path).isEmpty)
    }

    /// Both files together hold all of them, so the newer one gets full exactly once.
    @Test func manyAtOnceLoseNothing() async throws {
      let place = try Place(maxFileBytes: 7_000)
      let log = place.log
      try await withThrowingTaskGroup(of: Void.self) { group in
        for number in 0..<50 {
          group.addTask { try log.append(Self.record("action\(number)")) }
        }
        try await group.waitForAll()
      }
      #expect(try Set(log.records().map(\.action)).count == 50)
    }
  }
#endif
