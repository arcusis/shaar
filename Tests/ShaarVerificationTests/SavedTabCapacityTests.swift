// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import Foundation
import Testing

@testable import ArcusisBrowser
@testable import ShaarVerification

@Suite
struct SavedTabCapacityTests {
  @Test func capacitySizeRequiresAnExplicitSupportedModeAndCount() throws {
    let mode = "--probe-saved-tab-capacity"
    let flag = "--probe-capacity-tabs"
    #expect(try SavedTabCapacitySize.parse(arguments: [mode]) == .standard)
    #expect(try SavedTabCapacitySize.parse(arguments: [mode, flag, "1440"]) == .standard)
    for arguments in [
      [flag, "10000"], [mode, flag], [mode, flag, "0"], [mode, flag, "10001"],
      [mode, flag, "1000", flag, "10000"],
    ] {
      #expect(throws: SavedTabCapacityFailure.self) {
        try SavedTabCapacitySize.parse(arguments: arguments)
      }
    }
  }

  @MainActor
  @Test(arguments: [ScaleWorkspaceFixture.thousand, .tenThousand])
  func scaledWorkspaceRestoresOnlyTheRequestedTopology(scale: ScaleWorkspaceFixture) throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = URL(string: "http://127.0.0.1:43123/account")!
    let size = try SavedTabCapacitySize.parse(arguments: [
      "--probe-saved-tab-capacity", "--probe-capacity-tabs", String(scale.rawValue),
    ])
    #expect(size == .scale(scale))
    let initial = try SavedTabCapacityFixture.open(
      root: root, fixture: fixture, phase: "initial", size: size)
    let session = initial.store.session
    #expect(session.spaces.count == scale.spaceCount)
    #expect(session.spaces.flatMap(\.tabs).count == scale.rawValue)
    #expect(
      session.spaces.allSatisfy { space in
        guard let selected = space.selectedTabID else { return false }
        return space.tabs.allSatisfy { $0.url == fixture && !$0.keepAlive }
          && space.splits.count == 5 && space.folders.count == 3
          && !space.splits.contains { $0.tabIDs.contains(selected) }
      })
    let visits = session.spaces.prefix(size.visits)
    #expect(session.profiles.count == scale.profileCount)
    #expect(
      session.profiles.allSatisfy { profile in
        visits.count { $0.profileID == profile.id } == 2
      })
    try initial.recordExpectedRestartMetadata()
    let restart = try SavedTabCapacityFixture.open(
      root: root, fixture: fixture, phase: "restart", size: size)
    #expect(restart.store.session == session)
    #expect(restart.runID == initial.runID)
    #expect(throws: SavedTabCapacityFailure.self) {
      try SavedTabCapacityFixture.open(root: root, fixture: fixture, phase: "restart")
    }
  }

  @MainActor
  @Test func managedWorkspaceRestoresFourProfilesAnd1440TabsWithExactMetadata() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "saved-tab-capacity-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let fixtureURL = URL(string: "http://127.0.0.1:43123/account")!
    let initial = try SavedTabCapacityFixture.open(
      root: root, fixture: fixtureURL, phase: "initial")
    let session = initial.store.session
    #expect(session.profiles.count == 4)
    #expect(session.spaces.count == 12)
    #expect(session.spaces.flatMap(\.tabs).count == 1440)
    #expect(session.spaces.allSatisfy { $0.tabs.count == 120 })
    #expect(session.spaces.map(\.profileID) == (0..<12).map { session.profiles[$0 % 4].id })
    #expect(session.spaces.allSatisfy { $0.tabs.filter(\.isPinned).count == 15 })
    #expect(session.spaces.allSatisfy { $0.folders.count == 2 })
    #expect(session.selectedSpaceID == session.spaces[0].id)
    #expect(initial.initialCheckpoint.matches(initial.workspaceStore.workspace))
    #expect(FileManager.default.fileExists(atPath: initial.workspaceURL.path))
    #expect(FileManager.default.fileExists(atPath: initial.initialCheckpointURL.path))

    let selected = session.spaces[0].selectedTab!
    initial.store.nativeTabChanged(selected.id, url: selected.url, title: "Dynamic engine title")
    #expect(initial.workspaceStore.storageNotice == nil)
    #expect(
      initial.initialCheckpoint.matches(
        initial.workspaceStore.workspace, ignoringTabTitles: true))
    // A normal restart follows the host's flush; native metadata updates save asynchronously.
    #expect(initial.workspaceStore.persistSnapshot())
    try initial.recordExpectedRestartMetadata()
    let restartMetadata = try JSONDecoder().decode(
      SavedTabCapacityIdentityCheckpoint.self,
      from: Data(contentsOf: initial.restartCheckpointURL))
    let restored = try WorkspaceFile(
      url: initial.workspaceURL,
      legacySessionURL: root.appending(path: "unused-legacy-session.json")
    ).load()
    let durable = try #require(restored)
    #expect(restartMetadata.matches(durable))
    #expect(restartMetadata.runID == initial.runID)
    #expect(restartMetadata.spaces[0].tabs[0].title == "Dynamic engine title")

    let restarted = try SavedTabCapacityFixture.open(
      root: root, fixture: fixtureURL, phase: "restart")
    #expect(restarted.runID == initial.runID)
    #expect(restarted.initialCheckpoint == initial.initialCheckpoint)
    #expect(restartMetadata.matches(restarted.workspaceStore.workspace))
    #expect(restarted.store.session.selectedSpaceID == session.selectedSpaceID)
    #expect(restarted.store.session.profiles == session.profiles)
    #expect(
      restarted.store.session.spaces == initial.workspaceStore.workspace.windows[0].session.spaces)
  }

  @MainActor
  @Test func restartRejectsChangedIdentityMetadataAndUnboundCheckpoint() throws {
    for mutation in [
      "runID", "profile", "space", "tabID", "url", "title", "pin", "folder",
      "selection", "collapse", "window",
    ] {
      let root = FileManager.default.temporaryDirectory
        .appending(path: "saved-tab-capacity-tests-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }

      let fixtureURL = URL(string: "http://127.0.0.1:43123/account")!
      let initial = try SavedTabCapacityFixture.open(
        root: root, fixture: fixtureURL, phase: "initial")
      try initial.recordExpectedRestartMetadata()
      var checkpoint =
        try JSONSerialization.jsonObject(
          with: Data(contentsOf: initial.restartCheckpointURL)) as! [String: Any]
      var spaces = checkpoint["spaces"] as! [[String: Any]]
      var tabs = spaces[0]["tabs"] as! [[String: Any]]
      var folders = spaces[0]["folders"] as! [[String: Any]]
      switch mutation {
      case "runID": checkpoint["runID"] = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"
      case "profile": spaces[0]["profileID"] = UUID().uuidString
      case "space": spaces[0]["id"] = UUID().uuidString
      case "tabID": tabs[0]["id"] = UUID().uuidString
      case "url": tabs[0]["url"] = "http://127.0.0.1:43123/changed"
      case "title": tabs[0]["title"] = "Unexpected title"
      case "pin": tabs[0]["isPinned"] = !(tabs[0]["isPinned"] as! Bool)
      case "folder": tabs[0]["folderID"] = UUID().uuidString
      case "selection": spaces[0]["selectedTabID"] = UUID().uuidString
      case "collapse": folders[1]["isCollapsed"] = !(folders[1]["isCollapsed"] as! Bool)
      case "window": checkpoint["windowID"] = UUID().uuidString
      default: Issue.record("Unknown metadata mutation: \(mutation)")
      }
      spaces[0]["tabs"] = tabs
      spaces[0]["folders"] = folders
      checkpoint["spaces"] = spaces
      try JSONSerialization.data(withJSONObject: checkpoint)
        .write(to: initial.restartCheckpointURL, options: .atomic)
      #expect(throws: (any Error).self) {
        try SavedTabCapacityFixture.open(root: root, fixture: fixtureURL, phase: "restart")
      }
    }
  }
}
