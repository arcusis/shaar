// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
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
