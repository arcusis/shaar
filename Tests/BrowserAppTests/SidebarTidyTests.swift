// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Observation
import Testing

@testable import ArcusisBrowser

@Test func tidyFallbackGroupsBySiteAndPreservesTabOrder() async {
  let first = BrowserTab(url: URL(string: "https://b.example/one")!)
  let second = BrowserTab(url: URL(string: "https://a.example")!)
  let third = BrowserTab(url: URL(string: "https://b.example/two")!)
  let grouping: any SidebarTidyGrouping = SidebarSiteGrouping()
  let groups = await grouping.groups(for: [first, second, third])
  #expect(
    groups == [
      SidebarTidyGroup(topic: "a.example", tabIDs: [second.id]),
      SidebarTidyGroup(topic: "b.example", tabIDs: [first.id, third.id]),
    ])
}

@Test func tidyFallbackKeepsDifferentLocalPortsInSeparateGroups() async {
  let first = BrowserTab(url: URL(string: "http://localhost:3000/one")!)
  let second = BrowserTab(url: URL(string: "http://localhost:4000/two")!)
  let third = BrowserTab(url: URL(string: "http://localhost:3000/three")!)
  let ipv6 = BrowserTab(url: URL(string: "http://[::1]:8080/four")!)
  let groups = await SidebarSiteGrouping().groups(for: [first, second, third, ipv6])
  #expect(groups.count == 3)
  #expect(groups.first { $0.topic == "localhost:3000" }?.tabIDs == [first.id, third.id])
  #expect(groups.first { $0.topic == "localhost:4000" }?.tabIDs == [second.id])
  #expect(groups.first { $0.topic == "[::1]:8080" }?.tabIDs == [ipv6.id])
}

@Test @MainActor func emptyTidyResultKeepsManualTodayFolderMembership() throws {
  let store = BrowserStore()
  let space = store.session.selectedSpaceID
  store.perform(.open(URL(string: "https://example.com/one")!))
  let tab = try #require(store.session.selectedSpace.selectedTab)
  let folder = try #require(store.createFolder(name: "Manual", in: space, section: .today))
  #expect(store.moveTab(tab.id, from: space, to: space, folderID: folder))

  store.applyTidyGroups([], in: space)

  #expect(store.session.selectedSpace.tabs.first { $0.id == tab.id }?.folderID == folder)
}

@Test @MainActor func repeatingTidyDoesNotCreateDuplicateEmptyFolders() throws {
  let store = BrowserStore()
  let space = store.session.selectedSpaceID
  store.perform(.open(URL(string: "https://example.com/one")!))
  let first = try #require(store.session.selectedSpace.selectedTab?.id)
  store.perform(.open(URL(string: "https://example.com/two")!))
  let second = try #require(store.session.selectedSpace.selectedTab?.id)
  let group = SidebarTidyGroup(topic: "example.com", tabIDs: [first, second])

  store.applyTidyGroups([group], in: space)
  let firstFolder = try #require(store.session.selectedSpace.folders.first?.id)
  store.applyTidyGroups([group], in: space)

  #expect(store.session.selectedSpace.folders.map(\.id) == [firstFolder])
  #expect(store.session.selectedSpace.tabs.allSatisfy { $0.folderID == firstFolder })
}

@Test @MainActor func repeatedTopicProposalsFormOneUsefulGroup() throws {
  let store = BrowserStore()
  let space = store.session.selectedSpaceID
  store.perform(.open(URL(string: "https://example.com/one")!))
  let first = try #require(store.session.selectedSpace.selectedTab?.id)
  store.perform(.open(URL(string: "https://example.com/two")!))
  let second = try #require(store.session.selectedSpace.selectedTab?.id)
  let proposals = [
    SidebarTidyGroup(topic: "Research", tabIDs: [first]),
    SidebarTidyGroup(topic: "Research", tabIDs: [second]),
  ]

  store.applyTidyGroups(proposals, in: space)

  let folder = try #require(store.session.selectedSpace.folders.first)
  #expect(store.session.selectedSpace.folders.count == 1)
  #expect(folder.name == "Research")
  #expect(store.session.selectedSpace.tabs.allSatisfy { $0.folderID == folder.id })
}

@Test @MainActor func tidyExistingGroupsFocusedBenchmark() throws {
  let profile = BrowserProfile(name: "Scale")
  let folders = (0..<300).map { index in
    BrowserFolder(name: "Topic \(index)", isPinned: false)
  }
  let tabs = (0..<3_000).map { index in
    BrowserTab(
      url: URL(string: "https://example.test/\(index)")!, title: "Tab \(index)",
      isPinned: false, folderID: folders[index / 10].id)
  }
  let space = BrowserSpace(
    profileID: profile.id, name: "Main", symbol: "house", tint: .ocean,
    tabs: tabs, folders: folders)
  let session = try BrowserSession(
    profiles: [profile], spaces: [space], selectedSpaceID: space.id)
  let store = BrowserStore(session: session)
  let groups = folders.enumerated().map { index, folder in
    SidebarTidyGroup(
      topic: folder.name,
      tabIDs: Array(tabs[(index * 10)..<(index * 10 + 10)].map(\.id)))
  }

  let start = ContinuousClock.now
  store.applyTidyGroups(groups, in: space.id)
  print("tidyExistingGroupsFocusedBenchmark: \(start.duration(to: .now))")
  #expect(store.session.spaces[0].folders.count == folders.count)
}

@Test func tidyTopicPromptRejectsEmptyAndOversizedTabLists() {
  #expect(SidebarTopicGrouping.prompt(for: []) == nil)

  let atLimit = (0..<SidebarTopicGrouping.maxPromptTabCount).map { index in
    BrowserTab(url: URL(string: "https://site.example/\(index)")!, title: "T\(index)")
  }
  let prompt = SidebarTopicGrouping.prompt(for: atLimit)
  #expect(prompt != nil)
  #expect(prompt?.contains("\n0: T0 (site.example)") == true)
  #expect(prompt?.contains("\n59: T59 (site.example)") == true)

  let overTabLimit = (0..<(SidebarTopicGrouping.maxPromptTabCount + 1)).map { index in
    BrowserTab(url: URL(string: "https://site.example/\(index)")!, title: "T\(index)")
  }
  #expect(SidebarTopicGrouping.prompt(for: overTabLimit) == nil)

  let longTitle = String(repeating: "a", count: SidebarTopicGrouping.maxTitleCharacters)
  let longHost = String(repeating: "b", count: 55) + ".example"
  let overCharacterLimit = (0..<SidebarTopicGrouping.maxPromptTabCount).map { index in
    BrowserTab(url: URL(string: "https://\(longHost)/\(index)")!, title: longTitle)
  }
  #expect(SidebarTopicGrouping.prompt(for: overCharacterLimit) == nil)
}

@Test func tidyTopicPromptSanitizesControlCharactersWhitespaceAndBoundsFieldLength() throws {
  let longHost = String(repeating: "h", count: 62) + ".example"
  let expectedHost = String(longHost.prefix(SidebarTopicGrouping.maxHostCharacters))
  let boundaryTitle = String(repeating: "x", count: SidebarTopicGrouping.maxTitleCharacters - 1)
  let tabs = [
    BrowserTab(
      url: URL(string: "https://sub.example.com/path")!,
      title: "  First\n\tTitle\u{0000}\u{0007}  with   spaces  "),
    BrowserTab(
      url: URL(string: "https://\(longHost)/page")!,
      title: boundaryTitle + " tail"),
    BrowserTab(
      url: URL(string: "https://plain.example/page")!,
      title: String(repeating: "y", count: SidebarTopicGrouping.maxTitleCharacters + 10)),
  ]

  let prompt = try #require(SidebarTopicGrouping.prompt(for: tabs))
  #expect(prompt.contains("\n0: First Title with spaces (sub.example.com)"))
  #expect(!prompt.contains("\t"))
  #expect(!prompt.contains("\u{0000}"))
  #expect(!prompt.contains("\u{0007}"))
  #expect(prompt.contains("\n1: \(boundaryTitle) (\(expectedHost))"))
  let truncatedTitle = String(repeating: "y", count: SidebarTopicGrouping.maxTitleCharacters)
  #expect(prompt.contains("\n2: \(truncatedTitle) (plain.example)"))
}

@Test @MainActor func applyTidyGroupsMutatesSessionAtomicallyAndPreservesSplits() throws {
  let store = BrowserStore()
  let space = store.session.selectedSpaceID
  store.perform(.open(URL(string: "https://alpha.example/one")!))
  let a1 = try #require(store.session.selectedSpace.selectedTab?.id)
  store.perform(.open(URL(string: "https://alpha.example/two")!))
  let a2 = try #require(store.session.selectedSpace.selectedTab?.id)
  store.perform(.open(URL(string: "https://beta.example/one")!))
  let b1 = try #require(store.session.selectedSpace.selectedTab?.id)
  store.perform(.open(URL(string: "https://beta.example/two")!))
  let b2 = try #require(store.session.selectedSpace.selectedTab?.id)
  let didSplit = store.session.splitTabs(a1, a2, in: space)
  #expect(didSplit)

  var saveCount = 0
  store.onSessionChanged = { saveCount += 1 }
  let groups = [
    SidebarTidyGroup(topic: "Alpha", tabIDs: [a1, a2]),
    SidebarTidyGroup(topic: "Beta", tabIDs: [b1, b2]),
  ]

  store.applyTidyGroups(groups, in: space)
  #expect(saveCount == 1)
  #expect(store.session.selectedSpace.folders.map(\.name) == ["Alpha", "Beta"])
  let alphaFolder = try #require(
    store.session.selectedSpace.folders.first { $0.name == "Alpha" }?.id)
  let betaFolder = try #require(
    store.session.selectedSpace.folders.first { $0.name == "Beta" }?.id)
  #expect(store.session.selectedSpace.tabs.first { $0.id == a1 }?.folderID == alphaFolder)
  #expect(store.session.selectedSpace.tabs.first { $0.id == a2 }?.folderID == alphaFolder)
  #expect(store.session.selectedSpace.tabs.first { $0.id == b1 }?.folderID == betaFolder)
  #expect(store.session.selectedSpace.tabs.first { $0.id == b2 }?.folderID == betaFolder)
  #expect(store.session.selectedSpace.splits.first?.tabIDs == [a1, a2])

  nonisolated(unsafe) var observedSessionChanges = 0
  withObservationTracking {
    _ = store.session
  } onChange: {
    observedSessionChanges += 1
  }
  store.applyTidyGroups(groups, in: space)
  #expect(saveCount == 1)
  #expect(observedSessionChanges == 0)
}

@Test func sessionApplyTidyGroupsFiltersInvalidDuplicatePinnedAndOverlappingGroups() throws {
  var session = BrowserSession.fresh()
  let space = session.selectedSpaceID
  let firstOpened = session.open(URL(string: "https://one.example")!)
  let first = try #require(firstOpened)
  let secondOpened = session.open(URL(string: "https://two.example")!)
  let second = try #require(secondOpened)
  let pinnedOpened = session.open(URL(string: "https://pinned.example")!)
  let pinned = try #require(pinnedOpened)
  session.togglePin(pinned)

  let unknownSpaceApplied = session.applyTidyGroups(
    [SidebarTidyGroup(topic: "X", tabIDs: [first, second])], in: UUID())
  #expect(!unknownSpaceApplied)
  let blankTopicApplied = session.applyTidyGroups(
    [SidebarTidyGroup(topic: "   ", tabIDs: [first, second])], in: space)
  #expect(!blankTopicApplied)
  let duplicateTabApplied = session.applyTidyGroups(
    [SidebarTidyGroup(topic: "Dup", tabIDs: [first, first])], in: space)
  #expect(!duplicateTabApplied)
  let pinnedTabApplied = session.applyTidyGroups(
    [SidebarTidyGroup(topic: "Pinned", tabIDs: [first, pinned])], in: space)
  #expect(!pinnedTabApplied)

  let applied = session.applyTidyGroups(
    [
      SidebarTidyGroup(topic: "First", tabIDs: [first, first, second]),
      SidebarTidyGroup(topic: "Second", tabIDs: [second, first]),
    ], in: space)
  #expect(applied)
  #expect(session.selectedSpace.folders.map(\.name) == ["First"])
  let folderID = try #require(session.selectedSpace.folders.first?.id)
  #expect(session.selectedSpace.tabs.first { $0.id == first }?.folderID == folderID)
  #expect(session.selectedSpace.tabs.first { $0.id == second }?.folderID == folderID)
  #expect(session.selectedSpace.tabs.first { $0.id == pinned }?.folderID == nil)
}
