// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

private func workspaceFixture() throws -> BrowserSession {
  var session = BrowserSession.fresh()
  let root = session.selectedSpaceID
  let pin = session.open(URL(string: "https://example.com/pinned")!)!
  session.togglePin(pin)
  let folder = session.addFolder(name: "Tools", in: root)!
  _ = session.moveTab(pin, from: root, to: root, folderID: folder)
  _ = session.toggleFolder(folder, in: root)
  let ordinary = session.open(URL(string: "https://example.com/ordinary")!)!
  let closed = session.open(URL(string: "https://example.com/closed")!)!
  session.closeTab(closed)
  session.selectTab(ordinary, in: root)
  return session
}

@Test func sessionFolderRowsValidationFocusedBenchmark() throws {
  let profile = BrowserProfile(name: "Folders")
  let folders = (0..<300).map { index in
    BrowserFolder(name: "Folder \(index)", isPinned: index.isMultiple(of: 2))
  }
  let tabs = (0..<1_000).map { index in
    let folder = folders[index % folders.count]
    return BrowserTab(
      url: URL(string: "https://example.test/\(index)")!,
      isPinned: folder.isPinned, folderID: folder.id)
  }
  let space = BrowserSpace(
    profileID: profile.id, name: "Folders", symbol: "folder", tint: .ocean,
    tabs: tabs, folders: folders)
  let session = try BrowserSession(profiles: [profile], spaces: [space], selectedSpaceID: space.id)

  let start = ContinuousClock.now
  for _ in 0..<20 { try session.validate() }
  print("sessionFolderRowsValidationFocusedBenchmark: \(start.duration(to: .now))")
}

@Test func workspaceUpdatePinnedReferenceMapFocusedBenchmark() throws {
  let profile = BrowserProfile(name: "Scale")
  let spaces = (0..<20).map { spaceIndex in
    let tabs = (0..<500).map { tabIndex in
      BrowserTab(
        url: URL(string: "https://example.test/\(spaceIndex)/\(tabIndex)")!,
        title: "Tab \(tabIndex)", isPinned: true)
    }
    return BrowserSpace(
      profileID: profile.id, name: "Space \(spaceIndex)", symbol: "house", tint: .ocean,
      tabs: tabs)
  }
  let session = try BrowserSession(
    profiles: [profile], spaces: spaces, selectedSpaceID: spaces[0].id)
  var workspace = try BrowserWorkspace(session: session)
  let windowID = try #require(workspace.windows.first?.id)

  let start = ContinuousClock.now
  for _ in 0..<5 { try workspace.updateWindow(windowID, session: session) }
  print("workspaceUpdatePinnedReferenceMapFocusedBenchmark: \(start.duration(to: .now))")
  #expect(workspace.window(windowID)?.pins.count == 10_000)
}

@Test func sessionFolderValidationFocusedBenchmark() throws {
  let profile = BrowserProfile(name: "Folders")
  let folders = (0..<300).map { index in
    BrowserFolder(name: "Folder \(index)", isPinned: index.isMultiple(of: 2))
  }
  let tabs = (0..<1_000).map { index in
    let folder = folders[index % folders.count]
    return BrowserTab(
      url: URL(string: "https://example.test/\(index)")!,
      isPinned: folder.isPinned, folderID: folder.id)
  }
  let space = BrowserSpace(
    profileID: profile.id, name: "Folders", symbol: "folder", tint: .ocean,
    tabs: tabs, folders: folders)
  let session = try BrowserSession(profiles: [profile], spaces: [space], selectedSpaceID: space.id)

  let start = ContinuousClock.now
  for _ in 0..<20 { try session.validate() }
  print("sessionFolderValidationFocusedBenchmark: \(start.duration(to: .now))")
}

@Test func workspaceMigrationPreservesLegacyBytesIDsAndRecoveryUntilExplicitSave() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let legacy = SessionFile(url: directory.appending(path: "session.json"))
  let original = try workspaceFixture()
  try legacy.save(original)
  let bytes = try Data(contentsOf: legacy.url)
  let file = WorkspaceFile(
    url: directory.appending(path: "workspace.json"), legacySessionURL: legacy.url)
  var workspace = try #require(try file.load())
  #expect(workspace.windows[0].session == original)
  #expect(try Data(contentsOf: legacy.url) == bytes)
  #expect(!FileManager.default.fileExists(atPath: file.url.path))
  let second = try workspace.addWindow(from: workspace.windows[0].id)
  try file.save(workspace)
  #expect(try file.load() == workspace)
  #expect(try Data(contentsOf: legacy.url) == bytes)
  #expect(workspace.focusedWindowID == second)
  let mode =
    try FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? NSNumber
  #expect(mode?.intValue == 0o600)
  try legacy.save(.fresh())
  #expect(try file.load() == workspace)
}

@Test func newWindowsShareDefinitionsAndProfilesWithFreshPinInstancesOnly() throws {
  let initial = try workspaceFixture()
  var workspace = try BrowserWorkspace(session: initial)
  let first = workspace.windows[0]
  let next = try workspace.addWindow(from: first.id)
  let second = try #require(workspace.window(next))
  #expect(second.session.profiles == initial.profiles)
  #expect(second.session.spaces.map(\.id) == initial.spaces.map(\.id))
  #expect(second.session.spaces.flatMap(\.tabs).allSatisfy { $0.isPinned })
  #expect(second.session.spaces.allSatisfy { $0.selectedTabID == nil })
  #expect(second.session.closedTabs.isEmpty)
  #expect(
    Set(second.session.spaces.flatMap(\.tabs).map(\.id)).isDisjoint(
      with: initial.spaces.flatMap(\.tabs).map(\.id)))
  #expect(second.pins.map(\.pinID) == first.pins.map(\.pinID))
  #expect(workspace.windows[0].session == initial)
  try workspace.validate()
}

@Test func restoringClosedWindowRestoresItsLocalTabsAndRecoveryState() throws {
  var workspace = try BrowserWorkspace(session: workspaceFixture())
  let original = try #require(workspace.windows.first)
  let geometry = WorkspaceWindowGeometry(x: 40, y: 60, width: 900, height: 700)
  try workspace.setGeometry(geometry, for: original.id)
  let closedWindow = try #require(workspace.window(original.id))
  try workspace.removeWindow(original.id)

  let restoredID = try workspace.restoreWindow(closedWindow)
  let restored = try #require(workspace.window(restoredID))
  let originalSpace = try #require(closedWindow.session.spaces.first)
  let restoredSpace = try #require(restored.session.spaces.first { $0.id == originalSpace.id })
  let originalPinIDs = Set(originalSpace.tabs.filter(\.isPinned).map(\.id))
  let restoredPinIDs = Set(restoredSpace.tabs.filter(\.isPinned).map(\.id))

  #expect(restored.geometry == geometry)
  #expect(restoredSpace.tabs.filter { !$0.isPinned } == originalSpace.tabs.filter { !$0.isPinned })
  #expect(restoredSpace.selectedTabID == originalSpace.selectedTabID)
  #expect(restored.session.closedTabs == closedWindow.session.closedTabs)
  #expect(restoredPinIDs.isDisjoint(with: originalPinIDs))
  try workspace.validate()
}

@Test func restoringClosedWindowKeepsCurrentSharedWorkspaceDefinitions() throws {
  var workspace = try BrowserWorkspace(session: workspaceFixture())
  let closedID = try #require(workspace.windows.first?.id)
  let survivingID = try workspace.addWindow(from: closedID)
  let closedWindow = try #require(workspace.window(closedID))
  let selectedTabID = closedWindow.session.selectedSpace.selectedTabID
  try workspace.removeWindow(closedID)

  let currentProfileID = closedWindow.session.selectedSpace.profileID
  try workspace.renameProfile(currentProfileID, name: "Current profile")
  let currentFavoriteID = try #require(
    try workspace.addFavorite(
      windowID: survivingID, profileID: currentProfileID,
      originalURL: URL(string: "https://current.example/favorite")!))

  let restoredID = try workspace.restoreWindow(closedWindow, from: survivingID)
  let restored = try #require(workspace.window(restoredID))

  #expect(
    restored.session.profiles.first { $0.id == currentProfileID }?.name == "Current profile")
  #expect(restored.session.selectedSpace.profileID == currentProfileID)
  #expect(restored.session.favorites.contains { $0.id == currentFavoriteID })
  #expect(restored.session.selectedSpace.selectedTabID == selectedTabID)
  try workspace.validate()
}

@Test func restoringClosedWindowDropsLocalPagesAndHistoryAfterProfileChange() throws {
  var initial = try workspaceFixture()
  let originalSpace = initial.selectedSpaceID
  let previousTab = try #require(initial.selectedSpace.selectedTabID)
  let other = try #require(initial.spaces.first { $0.id != originalSpace })
  initial.selectSpace(other.id)
  let retainedTab = initial.open(URL(string: "https://example.com/retained")!)!
  let retainedClosed = initial.open(URL(string: "https://example.com/recoverable")!)!
  initial.closeTab(retainedClosed)
  var workspace = try BrowserWorkspace(session: initial)
  let closed = try #require(workspace.windows.first)
  let survivor = try workspace.addWindow(from: closed.id)
  try workspace.removeWindow(closed.id)
  try workspace.setSpaceProfile(originalSpace, to: other.profileID)

  let restoredID = try workspace.restoreWindow(closed, from: survivor)
  let session = try #require(workspace.window(restoredID)?.session)
  let reassigned = try #require(session.spaces.first { $0.id == originalSpace })
  #expect(reassigned.profileID == other.profileID)
  #expect(!reassigned.tabs.contains { $0.id == previousTab })
  #expect(reassigned.tabs.count == 1 && reassigned.tabs.allSatisfy(\.isPinned))
  #expect(session.selectedSpace.selectedTabID == retainedTab)
  #expect(session.closedTabs.map(\.id) == [retainedClosed])
  try workspace.validate()
}

@Test func restoringClosedWindowNeverTransfersFavoriteNavigationToAnotherProfile() throws {
  var initial = BrowserSession.fresh()
  let owner = initial.selectedSpace.profileID
  let other = try #require(initial.profiles.first { $0.id != owner })
  let favorite = initial.addFavorite(
    profileID: owner, originalURL: URL(string: "https://example.com/original")!)!
  let savedPage = initial.openFavorite(favorite)
  #expect(savedPage != nil)
  var workspace = try BrowserWorkspace(session: initial)
  let closed = try #require(workspace.windows.first)
  let survivor = try workspace.addWindow(from: closed.id)
  try workspace.removeWindow(closed.id)
  try workspace.removeFavorite(windowID: survivor, favoriteID: favorite, disposition: .closePage)
  let replacement = URL(string: "https://example.com/replacement")!
  try workspace.addFavorite(
    windowID: survivor, profileID: other.id, originalURL: replacement, id: favorite)

  let restoredID = try workspace.restoreWindow(closed, from: survivor)
  let session = try #require(workspace.window(restoredID)?.session)
  let page = try #require(session.favoritePages.first { $0.favoriteID == favorite })
  #expect(session.selectedSpace.selectedFavoriteID == nil)
  #expect(page.tab.url == replacement && page.tab.id != savedPage)
  try workspace.validate()
}

@Test func restoringClosedWindowRepairsRemovedTodayFolderMembership() throws {
  var initial = BrowserSession.fresh()
  let space = initial.selectedSpaceID
  let parent = initial.addFolder(name: "Parent", in: space, section: .today)!
  let child = initial.addFolder(name: "Child", in: space, section: .today, parentID: parent)!
  let openTab = initial.open(URL(string: "https://example.com/open")!)!
  let closedTab = initial.open(URL(string: "https://example.com/closed")!)!
  for tab in [openTab, closedTab] {
    let grouped = initial.moveTab(tab, from: space, to: space, folderID: child)
    #expect(grouped)
  }
  initial.closeTab(closedTab)
  var workspace = try BrowserWorkspace(session: initial)
  let closed = try #require(workspace.windows.first)
  let survivor = try workspace.addWindow(from: closed.id)
  try workspace.removeWindow(closed.id)
  var peer = try #require(workspace.window(survivor)?.session)
  let removed = peer.removeFolder(child, in: space)
  #expect(removed)
  try workspace.updateWindow(survivor, session: peer)

  let restoredID = try workspace.restoreWindow(closed, from: survivor)
  let session = try #require(workspace.window(restoredID)?.session)
  let restored = try #require(session.selectedSpace.tabs.first { $0.id == openTab })
  #expect(!restored.isPinned && restored.folderID == nil)
  #expect(session.closedTabs.first { $0.id == closedTab }?.tab.folderID == parent)
  try workspace.validate()
}

@Test func keepAlivePinnedDefinitionReachesNewWindows() throws {
  var session = try workspaceFixture()
  let firstPin = session.selectedSpace.tabs.first { $0.isPinned }
  let pin = try #require(firstPin)
  let marked = session.setKeepAlive(true, for: pin.id)
  #expect(marked)
  var workspace = try BrowserWorkspace(session: session)
  let secondID = try workspace.addWindow(from: workspace.windows[0].id)
  let second = try #require(workspace.window(secondID))
  let nextPin = second.session.selectedSpace.tabs.first { $0.isPinned }
  #expect(nextPin?.keepAlive == true)
}

@Test func workspaceLegacyV1AndV2MigrationPreservesIDsAndNilSelection() throws {
  for version in [1, 2] {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let profile = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"
    let space = "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB"
    let tab = "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC"
    var record: [String: Any] = [
      "id": space, "profileID": profile, "name": "Legacy", "symbol": "house", "tint": "ocean",
      "tabs": [
        ["id": tab, "url": "https://example.com/legacy", "title": "Legacy pin", "isPinned": true]
      ],
    ]
    if version == 2 { record["folders"] = [] }
    let wire: [String: Any] = [
      "version": version, "profiles": [["id": profile, "name": "Account"]],
      "spaces": [record], "selectedSpaceID": space,
    ]
    let file = WorkspaceFile(
      url: directory.appending(path: "workspace.json"),
      legacySessionURL: directory.appending(path: "session.json"))
    let bytes = try JSONSerialization.data(withJSONObject: wire)
    try bytes.write(to: file.legacySessionURL)
    let migrated = try #require(try file.load())
    #expect(migrated.windows[0].session.version == BrowserSession.currentVersion)
    #expect(migrated.windows[0].session.selectedSpace.selectedTabID == nil)
    #expect(migrated.windows[0].session.profiles[0].id.uuidString == profile)
    #expect(migrated.windows[0].session.selectedSpace.id.uuidString == space)
    #expect(migrated.windows[0].session.selectedSpace.tabs[0].id.uuidString == tab)
    #expect(!FileManager.default.fileExists(atPath: file.url.path))
    try file.save(migrated)
    #expect(try file.load() == migrated)
    #expect(try Data(contentsOf: file.legacySessionURL) == bytes)
  }
}

@Test func pinnedNavigationStaysWindowLocalAndNewWindowsUseOriginalPinAddress() throws {
  var workspace = try BrowserWorkspace(session: workspaceFixture())
  let firstID = workspace.windows[0].id
  let secondID = try workspace.addWindow(from: firstID)
  let secondBefore = workspace.window(secondID)!
  let definition = workspace.catalog.spaces.flatMap(\.tabs)[0]
  var first = workspace.window(firstID)!.session
  let pin = first.spaces.flatMap(\.tabs).first(where: \.isPinned)!
  _ = first.updateTab(
    pin.id, url: URL(string: "https://example.com/active-navigation")!, title: "Current document")
  try workspace.updateWindow(firstID, session: first)
  #expect(workspace.catalog.spaces.flatMap(\.tabs)[0] == definition)
  #expect(workspace.window(secondID) == secondBefore)
  let thirdID = try workspace.addWindow(from: firstID)
  #expect(workspace.window(thirdID)!.session.spaces.flatMap(\.tabs)[0].url == definition.url)
  #expect(workspace.window(firstID)!.session == first)
}

@Test func sharedPinRemovalRetainsOtherWindowsLiveDocumentAndSelection() throws {
  var workspace = try BrowserWorkspace(session: workspaceFixture())
  let firstID = workspace.windows[0].id
  let secondID = try workspace.addWindow(from: firstID)
  var second = workspace.window(secondID)!.session
  let secondPin = second.spaces.flatMap(\.tabs)[0]
  second.selectTab(secondPin.id, in: second.spaces[0].id)
  _ = second.updateTab(
    secondPin.id, url: URL(string: "https://example.com/unsaved-view")!, title: "Retained")
  try workspace.updateWindow(secondID, session: second)
  var first = workspace.window(firstID)!.session
  first.closeTab(first.spaces.flatMap(\.tabs).first(where: \.isPinned)!.id)
  try workspace.updateWindow(firstID, session: first)
  let retained = workspace.window(secondID)!.session
  #expect(workspace.catalog.spaces.flatMap(\.tabs).isEmpty)
  #expect(workspace.window(secondID)!.pins.isEmpty)
  #expect(retained.selectedSpace.selectedTabID == secondPin.id)
  #expect(
    retained.selectedSpace.selectedTab?.url.absoluteString == "https://example.com/unsaved-view")
  #expect(retained.selectedSpace.selectedTab?.isPinned == false)
  #expect(retained.selectedSpace.selectedTab?.folderID == nil)
  #expect(retained.closedTabs.isEmpty)
  #expect(workspace.window(firstID)!.session.closedTabs.count == first.closedTabs.count)
}

@Test func sharedPinMovesAndMetadataPreserveOtherWindowsIDsAndLocalFolderCollapse() throws {
  var initial = try workspaceFixture()
  let source = initial.spaces[0].id
  let shared = initial.addSpace(name: "Shared", sharingProfile: initial.spaces[0].profileID)!
  initial.selectSpace(source)
  var workspace = try BrowserWorkspace(session: initial)
  let firstID = workspace.windows[0].id
  let secondID = try workspace.addWindow(from: firstID)
  var second = workspace.window(secondID)!.session
  let instance = second.spaces[0].tabs[0]
  second.selectTab(instance.id, in: source)
  _ = second.toggleFolder(second.spaces[0].folders[0].id, in: source)
  try workspace.updateWindow(secondID, session: second)
  var first = workspace.window(firstID)!.session
  _ = first.updateSpace(source, name: "Renamed", tint: .rose)
  try workspace.updateWindow(firstID, session: first)
  #expect(workspace.window(secondID)!.session.spaces[0].folders[0].isCollapsed)
  let original = first.spaces[0].tabs.first(where: \.isPinned)!
  let moved = first.moveTab(original.id, from: source, to: shared, pinned: true)
  #expect(moved)
  try workspace.updateWindow(firstID, session: first)
  let projected = workspace.window(secondID)!.session
  #expect(projected.selectedSpaceID == shared)
  #expect(projected.selectedSpace.selectedTabID == instance.id)
  #expect(projected.selectedSpace.tabs[0].id == instance.id)
  #expect(projected.spaces[0].name == "Renamed" && projected.spaces[0].tint == .rose)
  #expect(projected.selectedSpace.profileID == initial.spaces[0].profileID)
}

@Test func conflictingLiveArchivedAndProfileOwnershipIsRejectedWithoutMutation() throws {
  var workspace = try BrowserWorkspace(session: workspaceFixture())
  let firstID = workspace.windows[0].id
  let secondID = try workspace.addWindow(from: firstID)
  let before = workspace
  var second = workspace.window(secondID)!.session
  second.spaces[0].tabs.append(workspace.windows[0].session.spaces[0].tabs.first { !$0.isPinned }!)
  #expect(throws: WorkspaceError.self) { try workspace.updateWindow(secondID, session: second) }
  #expect(workspace == before)
  second = workspace.window(secondID)!.session
  second.closedTabs = workspace.windows[0].session.closedTabs
  #expect(throws: WorkspaceError.self) { try workspace.updateWindow(secondID, session: second) }
  #expect(workspace == before)
  var changed = workspace.windows[0].session
  changed.spaces[0] = BrowserSpace(
    id: changed.spaces[0].id, profileID: changed.spaces[1].profileID, name: "Foreign",
    symbol: "house", tint: .ocean, tabs: changed.spaces[0].tabs, folders: changed.spaces[0].folders)
  changed.closedTabs = []
  #expect(throws: WorkspaceError.self) { try workspace.updateWindow(firstID, session: changed) }
  #expect(workspace == before)
  #expect(throws: WorkspaceError.self) { try workspace.updateWindow(UUID(), session: changed) }
  #expect(workspace == before)
}

@Test func sharedFolderMovesPreserveAnotherWindowsLocalCollapseState() throws {
  var initial = try workspaceFixture()
  let source = initial.spaces[0].id
  let folder = initial.spaces[0].folders[0].id
  let shared = initial.addSpace(name: "Shared folder", sharingProfile: initial.spaces[0].profileID)!
  var workspace = try BrowserWorkspace(session: initial)
  let firstID = workspace.windows[0].id
  let secondID = try workspace.addWindow(from: firstID)
  var second = workspace.window(secondID)!.session
  _ = second.toggleFolder(folder, in: source)
  try workspace.updateWindow(secondID, session: second)
  var first = workspace.window(firstID)!.session
  let moved = first.moveFolder(folder, from: source, to: shared)
  #expect(moved)
  try workspace.updateWindow(firstID, session: first)
  let destination = workspace.window(secondID)!.session.spaces.first { $0.id == shared }!
  #expect(destination.folders[0].id == folder && destination.folders[0].isCollapsed)
  #expect(destination.tabs[0].folderID == folder)
}

@Test func removingSharedNestedFolderPromotesPeerClosedTabRecovery() throws {
  var initial = BrowserSession.fresh()
  let space = initial.selectedSpaceID
  let parent = initial.addFolder(name: "Parent", in: space)!
  let child = initial.addFolder(name: "Child", in: space, parentID: parent)!
  var workspace = try BrowserWorkspace(session: initial)
  let firstID = workspace.windows[0].id
  let secondID = try workspace.addWindow(from: firstID)
  var second = workspace.window(secondID)!.session
  let tab = second.open(URL(string: "https://example.com/closed")!)!
  let grouped = second.moveTab(tab, from: space, to: space, folderID: child)
  #expect(grouped)
  second.closeTab(tab)
  try workspace.updateWindow(secondID, session: second)

  var first = workspace.window(firstID)!.session
  let removed = first.removeFolder(child, in: space)
  #expect(removed)
  try workspace.updateWindow(firstID, session: first)
  var projected = workspace.window(secondID)!.session
  let reopened = try #require({ projected.reopenClosedTab(tab, in: space) }())
  #expect(projected.selectedSpace.tabs.first { $0.id == reopened }?.folderID == parent)
  try projected.validate()
}

@Test func sharedSpaceRenameKeepsPeerTodayTabInItsFolder() throws {
  var initial = BrowserSession.fresh()
  let space = initial.selectedSpaceID
  let folder = initial.addFolder(name: "Reading", in: space, section: .today)!
  var workspace = try BrowserWorkspace(session: initial)
  let firstID = workspace.windows[0].id
  let secondID = try workspace.addWindow(from: firstID)
  var second = workspace.window(secondID)!.session
  let tab = second.open(URL(string: "https://example.com/article")!)!
  let grouped = second.moveTab(tab, from: space, to: space, folderID: folder)
  #expect(grouped)
  try workspace.updateWindow(secondID, session: second)
  #expect(
    workspace.window(secondID)!.session.selectedSpace.tabs.first { $0.id == tab }?.folderID
      == folder)

  var first = workspace.window(firstID)!.session
  let renamed = first.updateSpace(space, name: "Renamed", tint: .rose)
  #expect(renamed)
  try workspace.updateWindow(firstID, session: first)
  let projected = workspace.window(secondID)!.session
  #expect(projected.selectedSpace.tabs.first { $0.id == tab }?.folderID == folder)
  #expect(projected.selectedSpace.tabs.first { $0.id == tab }?.isPinned == false)
  try workspace.validate()
}

@Test func lastWindowClosurePreservesCatalogAndReopeningDoesNotRestoreClosedLivePages() throws {
  var workspace = try BrowserWorkspace(session: workspaceFixture())
  let catalog = workspace.catalog
  try workspace.removeWindow(workspace.windows[0].id)
  #expect(workspace.windows.isEmpty && workspace.focusedWindowID == nil)
  #expect(workspace.catalog == catalog)
  workspace = try JSONDecoder().decode(BrowserWorkspace.self, from: JSONEncoder().encode(workspace))
  let reopened = try workspace.addWindow()
  #expect(workspace.window(reopened)!.session.spaces.flatMap(\.tabs).allSatisfy { $0.isPinned })
  #expect(workspace.window(reopened)!.session.closedTabs.isEmpty)
  #expect(workspace.catalog == catalog)
}

@Test func futureMalformedAndAliasedWorkspaceFilesNeverFallBackToLegacy() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let legacy = SessionFile(url: directory.appending(path: "session.json"))
  try legacy.save(workspaceFixture())
  let file = WorkspaceFile(
    url: directory.appending(path: "workspace.json"), legacySessionURL: legacy.url)
  let workspace = try BrowserWorkspace(session: workspaceFixture())
  var future = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(workspace)) as? [String: Any])
  future["version"] = 999
  var alias = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(workspace)) as? [String: Any])
  let windows = try #require(alias["windows"] as? [[String: Any]])
  alias["windows"] = windows + windows
  for bad in [
    Data("{malformed".utf8), try JSONSerialization.data(withJSONObject: future),
    try JSONSerialization.data(withJSONObject: alias),
  ] {
    try bad.write(to: file.url)
    #expect(throws: (any Error).self) { _ = try file.load() }
    #expect(try Data(contentsOf: file.url) == bad)
  }
}

@Test func newPinsAndNewProfileSpacesPropagateWithoutCopyingOrdinaryTabs() throws {
  var workspace = try BrowserWorkspace(session: workspaceFixture())
  let firstID = workspace.windows[0].id
  let secondID = try workspace.addWindow(from: firstID)
  var first = workspace.windows[0].session
  let addedSpace = first.addSpace(name: "New account")!
  let newProfile = first.selectedSpace.profileID
  let tab = first.open(URL(string: "https://example.com/new-pin")!)!
  first.togglePin(tab)
  let ordinary = first.open(URL(string: "https://example.com/new-ordinary")!)!
  try workspace.updateWindow(firstID, session: first)
  let second = workspace.window(secondID)!.session
  let shared = try #require(second.spaces.first { $0.id == addedSpace })
  #expect(shared.profileID == newProfile)
  #expect(shared.tabs.count == 1 && shared.tabs[0].isPinned)
  #expect(shared.tabs[0].id != tab && shared.tabs[0].id != ordinary)
  #expect(shared.tabs[0].url == first.spaces.last!.tabs.first!.url)
  #expect(second.selectedSpaceID != addedSpace)
  #expect(workspace.window(firstID)!.session.selectedSpace.selectedTabID == ordinary)
  try workspace.validate()
}

/// It must not happen, but a damaged file can do it, and then the app must not end.
@Test func anIDInTwoWindowsHasOneOpenAddress() throws {
  var session = BrowserSession.fresh()
  let opened = session.open(URL(string: "https://first.example/")!)
  let tab = try #require(opened)
  var workspace = try BrowserWorkspace(session: session)
  workspace.windows.append(workspace.windows[0])
  workspace.windows[1].session.updateTab(
    tab, url: URL(string: "https://second.example/")!, title: "")

  #expect(workspace.openAddresses == [tab: URL(string: "https://first.example/")!])
}

/// A damaged file can hold a pinned tab whose pin is gone. Without an address of its own to go back
/// to, the tab goes, and it does not come up among the closed tabs.
@Test func aPinnedTabWithoutItsPinGoesWithItsPage() throws {
  var workspace = try BrowserWorkspace(session: workspaceFixture())
  let page = URL(string: "https://example.com/pinned")!
  let before = workspace.windows[0].session
  #expect(before.spaces.flatMap(\.tabs).contains { $0.isPinned && $0.url == page })
  workspace.windows[0].pins = []

  workspace.forgetPages { tab, _ in tab.url == page }

  let after = workspace.windows[0].session
  #expect(after.spaces.flatMap(\.tabs).map(\.url) == [URL(string: "https://example.com/ordinary")!])
  #expect(after.closedTabs == before.closedTabs)
}

@Test func restoreWindowRestoresSplitsAndFavoritePages() throws {
  var workspace = try BrowserWorkspace(session: .fresh())
  let firstWindowID = workspace.windows[0].id
  let profileID = workspace.catalog.profiles[0].id
  let favoriteID = try #require(
    try workspace.addFavorite(
      windowID: firstWindowID, profileID: profileID,
      originalURL: URL(string: "https://fav-origin.example/")!, title: "Origin"))
  let secondWindowID = try workspace.addWindow(from: firstWindowID)
  let navigatedFavorite = URL(string: "https://fav-origin.example/subpage")!
  _ = try workspace.openFavorite(windowID: secondWindowID, favoriteID: favoriteID)
  _ = try workspace.updateFavoritePage(
    windowID: secondWindowID, favoriteID: favoriteID, url: navigatedFavorite, title: "Subpage")

  var secondSession = try #require(workspace.window(secondWindowID)?.session)
  let spaceID = secondSession.selectedSpaceID
  let openedA = secondSession.open(URL(string: "https://split-a.example/")!)
  let openedB = secondSession.open(URL(string: "https://split-b.example/")!)
  let tabA = try #require(openedA)
  let tabB = try #require(openedB)
  let didSplit = secondSession.splitTabs(tabA, tabB, in: spaceID)
  #expect(didSplit)
  try workspace.updateWindow(secondWindowID, session: secondSession)

  let closedWindow = try #require(workspace.window(secondWindowID))
  try workspace.removeWindow(secondWindowID)

  let reopenedID = try workspace.restoreWindow(closedWindow, from: firstWindowID)
  let reopened = try #require(workspace.window(reopenedID))
  let reopenedSpace = try #require(reopened.session.spaces.first { $0.id == spaceID })
  #expect(reopenedSpace.splits.count == 1)
  #expect(Set(reopenedSpace.splits[0].root.paneIDs) == [tabA, tabB])
  #expect(
    reopened.session.favoritePages.first { $0.favoriteID == favoriteID }?.tab.url
      == navigatedFavorite)
  try workspace.validate()
}

@Test func clearAndForgetClosedTabsAcrossWindows() throws {
  var workspace = try BrowserWorkspace(session: .fresh())
  let profileA = workspace.catalog.profiles[0].id
  let profileB = workspace.catalog.profiles[1].id
  let spaceA = try #require(workspace.catalog.spaces.first { $0.profileID == profileA }?.id)
  let spaceB = try #require(workspace.catalog.spaces.first { $0.profileID == profileB }?.id)
  let firstID = workspace.windows[0].id
  let secondID = try workspace.addWindow(from: firstID)

  let closedA1 = ClosedBrowserTab(
    tab: BrowserTab(url: URL(string: "https://a1.example/")!, title: "A1"),
    spaceID: spaceA, profileID: profileA, index: 0)
  let closedA2 = ClosedBrowserTab(
    tab: BrowserTab(url: URL(string: "https://a2.example/")!, title: "A2"),
    spaceID: spaceA, profileID: profileA, index: 0)
  let closedB1 = ClosedBrowserTab(
    tab: BrowserTab(url: URL(string: "https://b1.example/")!, title: "B1"),
    spaceID: spaceB, profileID: profileB, index: 0)

  workspace.windows[0].session.closedTabs = [closedA1, closedA2, closedB1]
  workspace.windows[1].session.closedTabs = [closedA1, closedB1]
  #expect(workspace.window(secondID) != nil)

  workspace.forgetClosedTabs([closedA1.id])
  #expect(workspace.windows[0].session.closedTabs.map(\.id) == [closedA2.id, closedB1.id])
  #expect(workspace.windows[1].session.closedTabs.map(\.id) == [closedB1.id])

  workspace.clearClosedTabs(ofProfile: profileA)
  #expect(workspace.windows[0].session.closedTabs.map(\.id) == [closedB1.id])
  #expect(workspace.windows[1].session.closedTabs.map(\.id) == [closedB1.id])
}

@Test func forgettingPagesResetsPinsAndFavoritesAndDropsEmptyWindow() throws {
  var workspace = try BrowserWorkspace(session: workspaceFixture())
  let windowID = workspace.windows[0].id
  let profileID = workspace.catalog.profiles[0].id
  let favoriteOrigin = URL(string: "https://fav.example/home")!
  let favoriteVisited = URL(string: "https://fav.example/secret")!
  let favoriteID = try #require(
    try workspace.addFavorite(
      windowID: windowID, profileID: profileID, originalURL: favoriteOrigin, title: "Home"))
  _ = try workspace.openFavorite(windowID: windowID, favoriteID: favoriteID)
  _ = try workspace.updateFavoritePage(
    windowID: windowID, favoriteID: favoriteID, url: favoriteVisited, title: "Secret")

  let pinOrigin = URL(string: "https://example.com/pinned")!
  let pinVisited = URL(string: "https://example.com/pinned-secret")!
  let pinnedTabID = try #require(
    workspace.windows[0].session.spaces.flatMap(\.tabs).first { $0.isPinned }?.id)
  workspace.windows[0].session.updateTab(pinnedTabID, url: pinVisited, title: "Pinned Secret")

  let kept = try #require(
    workspace.windows[0].forgettingPages(in: workspace.catalog) { tab, _ in
      tab.url == pinVisited || tab.url == favoriteVisited
    })
  #expect(
    kept.session.spaces.flatMap(\.tabs).first { $0.id == pinnedTabID }?.url == pinOrigin)
  #expect(
    kept.session.favoritePages.first { $0.favoriteID == favoriteID }?.tab.url == favoriteOrigin)

  let dropped = workspace.windows[0].forgettingPages(in: workspace.catalog) { _, _ in true }
  #expect(dropped == nil)
}
