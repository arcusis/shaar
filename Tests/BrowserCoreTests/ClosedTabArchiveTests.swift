// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import CSQLite
import Foundation
import Testing

@Suite struct ClosedTabArchiveTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private var file: URL { folder.appending(path: "closed-tabs.sqlite") }

  private func tab(_ name: String, space: UUID, profile: UUID) -> ClosedBrowserTab {
    ClosedBrowserTab(
      tab: BrowserTab(url: URL(string: "https://example.com/\(name)")!, title: name),
      spaceID: space, profileID: profile, index: 2)
  }

  /// Changes the file from outside, as another version of the app could have done.
  private func change(_ sql: String) throws {
    var database: OpaquePointer?
    defer { sqlite3_close(database) }
    try #require(sqlite3_open(file.path, &database) == SQLITE_OK)
    try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
  }

  @Test func closedTabsSurviveARestartWithDateAndSpace() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = tab("first", space: UUID(), profile: UUID())
    let second = tab("second", space: UUID(), profile: UUID())
    do {
      let archive = ClosedTabArchive(url: file)
      archive.record(first, at: Date(timeIntervalSince1970: 1_000))
      archive.record(second, at: Date(timeIntervalSince1970: 2_000))
      #expect(try await archive.tabs().count == 2)
    }
    let archive = ClosedTabArchive(url: file)
    #expect(
      try await archive.tabs() == [
        ArchivedTab(closed: second, closedAt: Date(timeIntervalSince1970: 2_000)),
        ArchivedTab(closed: first, closedAt: Date(timeIntervalSince1970: 1_000)),
      ])
    let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]
    #expect(mode as? Int == 0o600)
  }

  @Test func tabsAreRemovedByTheTimeTheyWereClosed() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = ClosedTabArchive(url: file)
    let old = tab("old", space: UUID(), profile: UUID())
    archive.record(old, at: Date(timeIntervalSince1970: 999))
    archive.record(
      tab("edge", space: UUID(), profile: UUID()), at: Date(timeIntervalSince1970: 1_000))
    let limit = Date(timeIntervalSince1970: 1_000)

    #expect(try await archive.ids(closedBefore: limit) == [old.id])
    #expect(try await archive.tabs().count == 2)
    try await archive.removeNow([old.id])
    #expect(try await archive.tabs().map(\.closed.tab.title) == ["edge"])
  }

  @Test func theNewestTabsOfOneProfileAreFoundByTime() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = ClosedTabArchive(url: file)
    let profile = UUID()
    let edge = tab("edge", space: UUID(), profile: profile)
    archive.record(
      tab("old", space: UUID(), profile: profile), at: Date(timeIntervalSince1970: 999))
    archive.record(edge, at: Date(timeIntervalSince1970: 1_000))
    archive.record(
      tab("other", space: UUID(), profile: UUID()), at: Date(timeIntervalSince1970: 1_001))

    let found = try await archive.ids(
      ofProfile: profile, closedSince: Date(timeIntervalSince1970: 1_000))
    #expect(found == [edge.id])
  }

  @Test func removingFollowsTabSpaceAndProfile() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = ClosedTabArchive(url: file)
    let (work, home) = (UUID(), UUID())
    let (profile, other) = (UUID(), UUID())
    let single = tab("single", space: work, profile: profile)
    archive.record(single)
    archive.record(tab("kept", space: work, profile: profile))
    archive.record(tab("home", space: home, profile: other))
    archive.remove(single.id)
    #expect(Set(try await archive.tabs().map(\.closed.tab.title)) == ["kept", "home"])
    archive.remove(spaceID: home)
    #expect(try await archive.tabs().map(\.closed.tab.title) == ["kept"])
    try await archive.remove(profileID: profile)
    #expect(try await archive.tabs().isEmpty)
  }

  @Test func clearedAddressesAreNotLeftInTheFile() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = ClosedTabArchive(url: file)
    let profile = UUID()
    archive.record(tab("secret-address", space: UUID(), profile: profile))
    _ = try await archive.tabs()
    #expect(try Data(contentsOf: file).range(of: Data("secret-address".utf8)) != nil)
    try await archive.remove(profileID: profile)
    #expect(try Data(contentsOf: file).range(of: Data("secret-address".utf8)) == nil)
  }

  @Test func eachSpaceKeepsItsNewestTabs() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let (busy, quiet, profile) = (UUID(), UUID(), UUID())
    do {
      let archive = ClosedTabArchive(url: file)
      archive.record(
        tab("quiet", space: quiet, profile: profile), at: Date(timeIntervalSince1970: 1))
      for index in 0..<5 {
        archive.record(
          tab("busy-\(index)", space: busy, profile: profile),
          at: Date(timeIntervalSince1970: Double(10 + index)))
      }
      _ = try await archive.tabs()
    }
    let reopened = ClosedTabArchive(url: file, limitPerSpace: 2)
    #expect(try await reopened.tabs().map(\.closed.tab.title) == ["busy-4", "busy-3", "quiet"])
  }

  @Test func aDamagedFileDoesNotStopLaterTabsFromBeingKept() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(repeating: 0x41, count: 8_192).write(to: file)
    let archive = ClosedTabArchive(url: file)
    archive.record(tab("later", space: UUID(), profile: UUID()))
    #expect(try await archive.tabs().map(\.closed.tab.title) == ["later"])
  }

  @Test func aRowThatCannotBeReadDoesNotHideTheOthers() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = ClosedTabArchive(url: file)
    archive.record(tab("readable", space: UUID(), profile: UUID()))
    _ = try await archive.tabs()
    try change(
      """
      INSERT INTO closed_tabs VALUES ('empty', 'space', 'profile', 1, x'');
      INSERT INTO closed_tabs VALUES ('other', 'space', 'profile', 2, '{"tab": 1}');
      """)
    #expect(try await archive.tabs().map(\.closed.tab.title) == ["readable"])
  }

  @Test func aWindowIsKeptAsAWholeOrNotAtAll() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = ClosedTabArchive(url: file)
    let (space, refused, profile) = (UUID(), UUID(), UUID())
    _ = try await archive.tabs()
    try change(
      """
      CREATE TRIGGER refuse BEFORE INSERT ON closed_tabs WHEN NEW.space = '\(refused.uuidString)'
      BEGIN SELECT RAISE(ABORT, 'refused'); END
      """)
    archive.record([
      tab("first", space: space, profile: profile), tab("second", space: refused, profile: profile),
    ])
    #expect(try await archive.tabs().isEmpty)
    archive.record(tab("later", space: space, profile: profile))
    #expect(try await archive.tabs().map(\.closed.tab.title) == ["later"])
  }

  @Test func theFileIsNeverReachedThroughALink() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let target = folder.appending(path: "target")
    try Data("untouched".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
    let archive = ClosedTabArchive(url: file)
    archive.record(tab("page", space: UUID(), profile: UUID()))
    await #expect(throws: (any Error).self) { try await archive.tabs() }
    #expect(try Data(contentsOf: target) == Data("untouched".utf8))
  }

  @Test func thousandsOfTabsAreRecordedWithoutHoldingUpTheCaller() async throws {
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = ClosedTabArchive(url: file)
    let (space, profile) = (UUID(), UUID())
    let clock = ContinuousClock()
    let recording = clock.measure {
      for index in 0..<5_000 {
        archive.record(
          tab("page-\(index)", space: space, profile: profile),
          at: Date(timeIntervalSince1970: Double(index)))
      }
    }
    let written = try await clock.measure { _ = try await archive.remove(profileID: UUID()) }
    var tabs: [ArchivedTab] = []
    let reading = try await clock.measure { tabs = try await archive.tabs() }
    let atOnce = tabs.map(\.closed)
    let window = try await clock.measure {
      archive.record(atOnce)
      _ = try await archive.remove(profileID: UUID())
    }
    print("closedTabArchive 5000 at once: written=\(window)")
    print("closedTabArchive 5000: caller=\(recording) written=\(written) read=\(reading)")
    #expect(tabs.count == 5_000 && tabs.first?.closed.tab.title == "page-4999")
  }
}
