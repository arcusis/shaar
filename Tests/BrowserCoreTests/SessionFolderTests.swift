// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

@Test func folderReachabilityCountIncludesCollapsedDescendantsWithoutSidebarRows() throws {
  let pinnedRoot = BrowserFolder(name: "Pinned", isCollapsed: true, isPinned: true)
  let pinnedChild = BrowserFolder(
    name: "Pinned child", parentID: pinnedRoot.id, isCollapsed: true, isPinned: true)
  let todayRoot = BrowserFolder(name: "Today", isPinned: false)
  let space = BrowserSpace(
    profileID: UUID(), name: "Folders", symbol: "folder", tint: .ocean,
    folders: [pinnedRoot, pinnedChild, todayRoot])

  #expect(space.reachableFolderCount(isPinned: true) == 2)
  #expect(space.reachableFolderCount(isPinned: false) == 1)
  let session = try BrowserSession(
    profiles: [BrowserProfile(id: space.profileID, name: "Folders")], spaces: [space],
    selectedSpaceID: space.id)
  try session.validate()
}

@Test func folderMembershipLookupValidatesParentsAndTabs() {
  let root = BrowserFolder(name: "Root", isPinned: true)
  let child = BrowserFolder(name: "Child", parentID: root.id, isPinned: true)
  let tab = BrowserTab(
    url: URL(string: "https://example.test")!, isPinned: true, folderID: child.id)

  #expect(SessionFolderValidation.membershipIsValid(folders: [root, child], tabs: [tab]))
  #expect(
    !SessionFolderValidation.membershipIsValid(
      folders: [root, BrowserFolder(name: "Child", parentID: root.id)], tabs: [tab]))
  #expect(
    !SessionFolderValidation.membershipIsValid(
      folders: [root], tabs: [BrowserTab(url: tab.url, isPinned: true, folderID: child.id)]))
}

@Test func sessionValidationSkipsFolderTraversalWhenNoFoldersExist() {
  let space = BrowserSession.fresh().selectedSpace
  var traversals = 0

  let matches = SessionFolderValidation.folderItemsMatch(
    space,
    makeItems: {
      traversals += 1
      return []
    })

  #expect(matches)
  #expect(traversals == 0)
}

private let legacySession = Data(
  """
  {"version":1,"profiles":[{"id":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA","name":"Company"}],
  "spaces":[{"id":"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB","profileID":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA",
  "name":"Work","symbol":"briefcase","tint":"ocean","tabs":[{"id":"CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC",
  "url":"https://example.com/account","title":"Account","isPinned":true}]}],
  "selectedSpaceID":"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB"}
  """.utf8)

@Test func v1MigrationPreservesIDsMetadataAndNilSelectionWithoutRewritingInput() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let file = SessionFile(url: directory.appending(path: "session.json"))
  try legacySession.write(to: file.url)
  let session = try #require(try file.load())
  #expect(session.version == BrowserSession.currentVersion)
  #expect(session.profiles[0].id.uuidString == "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")
  #expect(session.selectedSpace.id.uuidString == "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")
  #expect(session.selectedSpace.selectedTabID == nil)
  #expect(session.selectedSpace.tabs[0].id.uuidString == "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC")
  #expect(session.selectedSpace.tabs[0].title == "Account")
  #expect(session.selectedSpace.tabs[0].isPinned)
  #expect(session.selectedSpace.tabs[0].folderID == nil)
  #expect(session.selectedSpace.folders.isEmpty)
  #expect(try Data(contentsOf: file.url) == legacySession)
  try file.save(session)
  #expect(try file.load() == session)
  let object = try #require(
    JSONSerialization.jsonObject(with: Data(contentsOf: file.url)) as? [String: Any])
  #expect(object["version"] as? Int == BrowserSession.currentVersion)
}

@Test func v2RejectsMissingFolderFieldsOrphanMembershipAndCycles() throws {
  let profile = BrowserProfile(name: "A")
  let folder = BrowserFolder(name: "Root")
  let child = BrowserFolder(name: "Child", parentID: folder.id)
  let url = URL(string: "https://example.com")!
  for folders in [
    [BrowserFolder(id: folder.id, name: "Root", parentID: folder.id)],
    [BrowserFolder(id: folder.id, name: "Root", parentID: child.id), child],
    [BrowserFolder(name: "Orphan", parentID: UUID())],
    [folder, folder], [BrowserFolder(name: " ")],
  ] {
    let space = BrowserSpace(
      profileID: profile.id, name: "A", symbol: "house", tint: .ocean, folders: folders)
    #expect(throws: SessionError.invalidState) {
      try BrowserSession(profiles: [profile], spaces: [space], selectedSpaceID: space.id)
    }
  }
  for tab in [
    BrowserTab(url: url, isPinned: false, folderID: folder.id),
    BrowserTab(url: url, isPinned: true, folderID: UUID()),
  ] {
    let space = BrowserSpace(
      profileID: profile.id, name: "A", symbol: "house", tint: .ocean, tabs: [tab],
      folders: [folder])
    #expect(throws: SessionError.invalidState) {
      try BrowserSession(profiles: [profile], spaces: [space], selectedSpaceID: space.id)
    }
  }
  var wire = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(BrowserSession.fresh()))
      as? [String: Any])
  var spaces = try #require(wire["spaces"] as? [[String: Any]])
  wire["version"] = 2
  wire["closedTabs"] = nil
  spaces[0]["folders"] = nil
  wire["spaces"] = spaces
  let missing = try JSONSerialization.data(withJSONObject: wire)
  #expect(throws: (any Error).self) { try JSONDecoder().decode(BrowserSession.self, from: missing) }
}

@Test func deepFolderTreesUseFiniteTraversalAndValidateEveryParent() throws {
  let profile = BrowserProfile(name: "A")
  var folders: [BrowserFolder] = []
  for index in 0..<2000 {
    folders.append(BrowserFolder(name: "Level \(index)", parentID: folders.last?.id))
  }
  let space = BrowserSpace(
    profileID: profile.id, name: "Deep", symbol: "folder", tint: .forest, folders: folders)
  let session = try BrowserSession(profiles: [profile], spaces: [space], selectedSpaceID: space.id)
  #expect(session.selectedSpace.pinnedItems().count == 2000)
  #expect(session.selectedSpace.folderPath(to: folders.last!.id).count == 2000)
  #expect(
    try JSONDecoder().decode(BrowserSession.self, from: JSONEncoder().encode(session)) == session)
}

@Test func collapsedFoldersRetainOrderAndExplicitTabSelectionRevealsAncestors() throws {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let opened = session.open(URL(string: "https://example.com/nested")!)
  let tab = try #require(opened)
  let added = session.addFolder(name: "Projects", in: space)
  let root = try #require(added)
  let nested = session.addFolder(name: "Accounts", in: space, parentID: root)
  let child = try #require(nested)
  let moved = session.moveTab(tab, from: space, to: space, folderID: child)
  #expect(moved)
  #expect(session.selectedSpace.selectedTab?.isPinned == true)
  let before = session.selectedSpace.orderedTabs
  _ = session.toggleFolder(root, in: space)
  #expect(session.selectedSpace.pinnedItems().count == 1)
  #expect(session.selectedSpace.orderedTabs == before)
  #expect(session.selectedSpace.selectedTabID == tab)
  session.selectTab(tab, in: space)
  #expect(session.selectedSpace.folderPath(to: child).allSatisfy { !$0.isCollapsed })
  session.togglePin(tab)
  #expect(session.selectedSpace.selectedTab?.folderID == nil)
  #expect(session.selectedSpace.selectedTab?.isPinned == false)
}

@Test func removingFolderPromotesContainersAndKeepsAllPagesAndSelection() throws {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let first = session.open(URL(string: "https://example.com/first")!)!
  let second = session.open(URL(string: "https://example.com/second")!)!
  let root = session.addFolder(name: "Root", in: space)!
  let child = session.addFolder(name: "Child", in: space, parentID: root)!
  _ = session.moveTab(first, from: space, to: space, folderID: child)
  _ = session.moveTab(second, from: space, to: space, folderID: root)
  let before = session.selectedSpace
  let removed = session.removeFolder(root, in: space)
  #expect(removed)
  #expect(session.selectedSpace.folders == [BrowserFolder(id: child, name: "Child")])
  #expect(session.selectedSpace.tabs.map(\.id) == before.tabs.map(\.id))
  #expect(session.selectedSpace.tabs.map(\.url) == before.tabs.map(\.url))
  #expect(session.selectedSpace.selectedTabID == before.selectedTabID)
  #expect(session.selectedSpace.tabs.first { $0.id == second }?.folderID == nil)
  #expect(session.selectedSpace.tabs.first { $0.id == first }?.folderID == child)
  try session.validate()
}

@Test func removingNestedFolderPromotesClosedTabRecoveryToParent() throws {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let parent = session.addFolder(name: "Parent", in: space)!
  let child = session.addFolder(name: "Child", in: space, parentID: parent)!
  let tab = session.open(URL(string: "https://example.com/closed")!)!
  let grouped = session.moveTab(tab, from: space, to: space, folderID: child)
  #expect(grouped)
  session.closeTab(tab)

  let removed = session.removeFolder(child, in: space)
  #expect(removed)
  let reopened = try #require({ session.reopenClosedTab(tab, in: space) }())
  #expect(session.selectedSpace.tabs.first { $0.id == reopened }?.folderID == parent)
  try session.validate()
}

@Test func todayFolderChildrenInheritTheirSectionAndMoveTogether() throws {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let root = session.addFolder(name: "Today", in: space, section: .today)!
  let child = session.addFolder(name: "Child", in: space, parentID: root)
  let nested = try #require(child)
  let pinned = session.addFolder(name: "Pinned", in: space)!
  let tab = session.open(URL(string: "https://notes.example")!)!
  let placed = session.moveTab(tab, from: space, to: space, folderID: nested)
  #expect(placed)
  #expect(session.selectedSpace.selectedTab?.isPinned == false)
  let before = session
  let conflict = session.addFolder(name: "Wrong", in: space, section: .pinned, parentID: root)
  #expect(conflict == nil)
  let rejected = session.moveFolder(root, from: space, to: space, parentID: pinned, pinned: false)
  #expect(!rejected)
  #expect(session == before)
  session.toggleFolder(nested, in: space)
  let moved = session.moveFolder(root, from: space, to: space, parentID: pinned)
  #expect(moved)
  let path = session.selectedSpace.folderPath(to: nested)
  #expect(path.map(\.id) == [nested, root, pinned])
  #expect(path.allSatisfy { $0.isPinned && !$0.isCollapsed })
  #expect(session.selectedSpace.selectedTab?.isPinned == true)
  let unpinned = session.moveFolder(root, from: space, to: space, pinned: false)
  #expect(unpinned)
  #expect(session.selectedSpace.selectedTabID == tab)
  #expect(session.selectedSpace.orderedTabs.map(\.id) == [tab])
  #expect(session.selectedSpace.selectedTab?.isPinned == false)
  try session.validate()
}

@Test func pinningAFolderWithATemporaryDescendantIsAtomic() throws {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let root = session.addFolder(name: "Today", in: space, section: .today)!
  let child = session.addFolder(name: "Child", in: space, section: .today, parentID: root)!
  let tab = BrowserTab(url: URL(string: "view-source:https://notes.example/")!, folderID: child)
  let inserted = session.insertNativeTab(
    tab, profileID: session.selectedSpace.profileID, openerID: nil, foreground: true)
  #expect(inserted == space)
  let before = session
  let moved = session.moveFolder(root, from: space, to: space, pinned: true)
  #expect(!moved)
  #expect(session == before)
  try session.validate()
}

@Test func folderSubtreesMoveOnlyWithinTheirProfileAndNeverCreateCycles() throws {
  var session = BrowserSession.fresh()
  let source = session.selectedSpace
  let other = session.spaces[1]
  let tab = session.open(URL(string: "https://example.com/account")!)!
  let root = session.addFolder(name: "Root", in: source.id)!
  let child = session.addFolder(name: "Child", in: source.id, parentID: root)!
  _ = session.moveTab(tab, from: source.id, to: source.id, folderID: child)
  let shared = session.addSpace(name: "Shared", sharingProfile: source.profileID)!
  let parent = session.addFolder(name: "Destination", in: shared)!
  session.selectSpace(source.id)
  let before = session
  let rejected = [
    session.moveFolder(root, from: source.id, to: other.id),
    session.moveFolder(root, from: source.id, to: source.id, parentID: child),
    session.moveFolder(child, from: source.id, to: shared, parentID: root),
  ]
  #expect(rejected == [false, false, false])
  #expect(session == before)
  let moved = session.moveFolder(root, from: source.id, to: shared, parentID: parent)
  #expect(moved)
  #expect(session.selectedSpaceID == shared)
  #expect(session.selectedSpace.selectedTabID == tab)
  #expect(session.selectedSpace.folderPath(to: child).map(\.id) == [child, root, parent])
  #expect(session.spaces.first { $0.id == source.id }?.tabs.isEmpty == true)
  #expect(session.spaces[1] == other)
  try session.validate()
  #expect(
    try JSONDecoder().decode(BrowserSession.self, from: JSONEncoder().encode(session)) == session)
}

@Test func movingSelectedFolderRevealsSourceFallbackTab() throws {
  var session = BrowserSession.fresh()
  let source = session.selectedSpaceID
  let remainingTab = session.open(URL(string: "https://example.com/remaining")!)!
  let remainingFolder = session.addFolder(name: "Remaining", in: source)!
  let placedRemaining = session.moveTab(
    remainingTab, from: source, to: source, folderID: remainingFolder)
  #expect(placedRemaining)
  let movingTab = session.open(URL(string: "https://example.com/moving")!)!
  let movingFolder = session.addFolder(name: "Moving", in: source)!
  let placedMoving = session.moveTab(movingTab, from: source, to: source, folderID: movingFolder)
  #expect(placedMoving)
  let profileID = session.selectedSpace.profileID
  let destination = session.addSpace(name: "Shared", sharingProfile: profileID)!
  session.selectSpace(source)
  let collapsed = session.toggleFolder(remainingFolder, in: source)
  #expect(collapsed)

  let moved = session.moveFolder(movingFolder, from: source, to: destination)
  #expect(moved)

  let sourceAfter = try #require(session.spaces.first { $0.id == source })
  #expect(sourceAfter.selectedTabID == remainingTab)
  #expect(sourceAfter.folderPath(to: remainingFolder).allSatisfy { !$0.isCollapsed })
}

@Test func closingSelectedTabRevealsFallbackInsideCollapsedFolder() throws {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let first = session.open(URL(string: "https://first.example")!)!
  let fallback = session.open(URL(string: "https://fallback.example")!)!
  let folder = session.addFolder(name: "Saved", in: space)!
  let moved = session.moveTab(fallback, from: space, to: space, folderID: folder)
  #expect(moved)
  let collapsed = session.toggleFolder(folder, in: space)
  #expect(collapsed)
  session.selectTab(first, in: space)
  #expect(session.selectedSpace.folderPath(to: folder).contains { $0.isCollapsed })

  session.closeTab(first)
  #expect(session.selectedSpace.selectedTabID == fallback)
  #expect(session.selectedSpace.folderPath(to: folder).allSatisfy { !$0.isCollapsed })
  try session.validate()
}

@Test func movingCollapsedFolderIntoEmptySpaceRevealsSelectedTab() throws {
  var session = BrowserSession.fresh()
  let source = session.selectedSpaceID
  let profileID = session.selectedSpace.profileID
  let movingTab = session.open(URL(string: "https://example.com/moving")!)!
  let folder = session.addFolder(name: "Projects", in: source)!
  let placed = session.moveTab(movingTab, from: source, to: source, folderID: folder)
  #expect(placed)
  _ = session.open(URL(string: "https://example.com/remaining")!)
  let collapsed = session.toggleFolder(folder, in: source)
  #expect(collapsed)
  let destination = session.addSpace(name: "Shared", sharingProfile: profileID)!
  session.selectSpace(source)

  let moved = session.moveFolder(folder, from: source, to: destination)

  #expect(moved)
  let destinationSpace = try #require(session.spaces.first { $0.id == destination })
  #expect(destinationSpace.selectedTabID == movingTab)
  #expect(destinationSpace.folderPath(to: folder).allSatisfy { !$0.isCollapsed })
}

@Test func commandSearchFindsCollapsedFolderContentsAndRevealsTheChosenContext() throws {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let tab = session.open(URL(string: "https://example.com/console")!)!
  let root = session.addFolder(name: "Projects", in: space)!
  let child = session.addFolder(name: "Infrastructure", in: space, parentID: root)!
  _ = session.moveTab(tab, from: space, to: space, folderID: child)
  _ = session.toggleFolder(root, in: space)
  let beforeCount = session.spaces.flatMap(\.tabs).count
  let results = CommandSearch.results(for: "Infrastructure", in: session)
  #expect(results.contains { $0.action == .folder(space: space, folder: child) })
  #expect(
    results.contains {
      $0.action == .tab(space: space, tab: tab) && $0.subtitle.contains("Projects / Infrastructure")
    })
  session.cycleSpace(by: 1)
  session.selectFolder(child, in: space)
  #expect(session.selectedSpaceID == space)
  #expect(session.selectedSpace.folderPath(to: child).allSatisfy { !$0.isCollapsed })
  #expect(session.spaces.flatMap(\.tabs).count == beforeCount)
}

@Test func renamingFolderTrimsNameAndRejectsBlankOrUnknownTargets() {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let folder = session.addFolder(name: "Draft", in: space)!
  let renamed = session.renameFolder(folder, in: space, name: "  Research \n")
  #expect(renamed)
  #expect(session.selectedSpace.folders.first?.name == "Research")
  let before = session
  let rejected = [
    session.renameFolder(folder, in: space, name: "   "),
    session.renameFolder(UUID(), in: space, name: "Missing"),
    session.renameFolder(folder, in: UUID(), name: "Elsewhere"),
  ]
  #expect(rejected == [false, false, false])
  #expect(session == before)
}

@Test func folderMoveBeforeTargetRequiresSiblingOutsideTheMovedSubtree() throws {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let first = session.addFolder(name: "First", in: space)!
  let second = session.addFolder(name: "Second", in: space)!
  let child = session.addFolder(name: "Child", in: space, parentID: first)!
  let before = session
  let rejected = [
    session.moveFolder(first, from: space, to: space, before: child),
    session.moveFolder(second, from: space, to: space, before: child),
    session.moveFolder(second, from: space, to: space, before: UUID()),
  ]
  #expect(rejected == [false, false, false])
  #expect(session == before)
  let moved = session.moveFolder(second, from: space, to: space, before: first)
  #expect(moved)
  #expect(session.selectedSpace.folders.filter { $0.parentID == nil }.map(\.id) == [second, first])
  try session.validate()
}

@Test func reopeningClosedTabFollowsFolderWhenFolderChangesSection() throws {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let opened = session.open(URL(string: "https://pinned.example")!)
  let tab = try #require(opened)
  session.togglePin(tab)
  let addedFolder = session.addFolder(name: "Pinned", in: space)
  let folder = try #require(addedFolder)
  let movedTab = session.moveTab(tab, from: space, to: space, folderID: folder)
  #expect(movedTab)
  session.closeTab(tab)

  let movedFolder = session.moveFolder(folder, from: space, to: space, pinned: false)
  #expect(movedFolder)
  let reopened = session.reopenClosedTab(tab, in: space)
  #expect(reopened != nil)
  #expect(session.selectedSpace.selectedTab?.isPinned == false)
  #expect(session.selectedSpace.selectedTab?.folderID == folder)
  try session.validate()
}
