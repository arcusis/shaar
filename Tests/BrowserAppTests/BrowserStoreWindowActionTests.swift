// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct BrowserStoreWindowActionTests {
  private struct Fixture {
    let store: BrowserStore
    let primaryProfile: UUID
    let otherProfile: UUID
    let primarySpace: UUID
    let otherSpace: UUID
    let primaryTab: UUID
    let otherTab: UUID
  }

  private func makeFixture() throws -> Fixture {
    let primary = BrowserProfile(name: "Personal")
    let other = BrowserProfile(name: "Research")
    let primaryTab = BrowserTab(
      url: try #require(URL(string: "https://example.test/notes")), title: "Project notes")
    let otherTab = BrowserTab(
      url: try #require(URL(string: "https://archive.example.test/report")),
      title: "Archived report")
    let primarySpace = BrowserSpace(
      profileID: primary.id, name: "Studio", symbol: "paintpalette", tint: .forest,
      tabs: [primaryTab])
    let otherSpace = BrowserSpace(
      profileID: other.id, name: "Research", symbol: "magnifyingglass", tint: .rose,
      tabs: [otherTab])
    let session = try BrowserSession(
      profiles: [primary, other], spaces: [primarySpace, otherSpace],
      selectedSpaceID: primarySpace.id)
    return Fixture(
      store: BrowserStore(sessionFile: nil, session: session), primaryProfile: primary.id,
      otherProfile: other.id, primarySpace: primarySpace.id, otherSpace: otherSpace.id,
      primaryTab: primaryTab.id, otherTab: otherTab.id)
  }

  @Test func overviewSelectionsNeedTheSpacesDrawerAndAMatchingProfile() throws {
    let fixture = try makeFixture()
    let store = fixture.store

    #expect(!store.selectLibrarySpace(fixture.otherSpace, expectedProfileID: fixture.otherProfile))
    #expect(!store.createLibrarySpace())
    #expect(store.showLibraryDrawer(.spaces))
    #expect(
      !store.selectLibrarySpace(fixture.otherSpace, expectedProfileID: fixture.primaryProfile))
    #expect(store.libraryDrawerSection == .spaces)

    #expect(store.selectLibrarySpace(fixture.otherSpace, expectedProfileID: fixture.otherProfile))
    #expect(store.session.selectedSpaceID == fixture.otherSpace)
    #expect(store.libraryDrawerSection == nil)
  }

  @Test func overviewTabSelectionOpensTheTabAndClosesTheDrawer() throws {
    let fixture = try makeFixture()
    let store = fixture.store
    #expect(store.showLibraryDrawer(.spaces))

    #expect(
      store.selectLibraryTab(
        fixture.otherTab, in: fixture.otherSpace, expectedProfileID: fixture.otherProfile))

    #expect(store.session.selectedSpaceID == fixture.otherSpace)
    #expect(store.session.selectedSpace.selectedTab?.id == fixture.otherTab)
    #expect(store.libraryDrawerSection == nil)
  }

  @Test func overviewEditAndCreateOpenTheSpaceEditor() throws {
    let fixture = try makeFixture()
    let store = fixture.store
    #expect(store.showLibraryDrawer(.spaces))
    #expect(!store.editLibrarySpace(fixture.otherSpace, expectedProfileID: fixture.primaryProfile))

    #expect(store.editLibrarySpace(fixture.otherSpace, expectedProfileID: fixture.otherProfile))
    #expect(store.spaceEditor == .edit(fixture.otherSpace))
    #expect(store.libraryDrawerSection == nil)

    store.spaceEditor = nil
    #expect(store.showLibraryDrawer(.spaces))
    #expect(store.createLibrarySpace())
    #expect(store.spaceEditor == .create)
    #expect(store.libraryDrawerSection == nil)
  }

  @Test func keepAliveChangesOnlyWhenTheValueDiffers() throws {
    let fixture = try makeFixture()
    let store = fixture.store

    store.setKeepAlive(true, for: fixture.primaryTab)
    #expect(store.session.selectedSpace.tabs.first?.keepAlive == true)

    store.setKeepAlive(true, for: fixture.primaryTab)
    store.setKeepAlive(false, for: fixture.primaryTab)
    #expect(store.session.selectedSpace.tabs.first?.keepAlive == false)
  }

  @Test func foldersToggleOnlyInTheSelectedSpaceWithoutASheet() throws {
    let fixture = try makeFixture()
    let store = fixture.store
    let folder = try #require(store.createFolder(name: "Reading", in: fixture.primarySpace))
    func collapsed() -> Bool? {
      store.session.selectedSpace.folders.first { $0.id == folder }?.isCollapsed
    }
    let initial = try #require(collapsed())

    store.toggleFolder(folder, in: fixture.otherSpace)
    #expect(collapsed() == initial)

    store.toggleFolder(folder, in: fixture.primarySpace)
    #expect(collapsed() == !initial)

    store.sheet = .library(profileID: fixture.primaryProfile, section: .history)
    store.toggleFolder(folder, in: fixture.primarySpace)
    #expect(collapsed() == !initial)
  }

  @Test func reassigningASpaceMovesItToTheProfileAndRejectsUnknownOnes() throws {
    let fixture = try makeFixture()
    let store = fixture.store

    #expect(!store.setSpaceProfile(fixture.primarySpace, to: UUID()))
    #expect(store.setSpaceProfile(fixture.primarySpace, to: fixture.otherProfile))
    #expect(store.session.selectedSpace.profileID == fixture.otherProfile)
  }

  @Test func profileReassignmentDefersToTheWindowHandlerWhenInstalled() throws {
    let fixture = try makeFixture()
    let store = fixture.store
    var requested: [(UUID, UUID)] = []
    store.onSetSpaceProfile = { space, profile in
      requested.append((space, profile))
      return false
    }

    #expect(!store.setSpaceProfile(fixture.primarySpace, to: fixture.otherProfile))

    #expect(requested.count == 1)
    #expect(store.session.selectedSpace.profileID == fixture.primaryProfile)
  }

  @Test func aToastClearsItselfAfterItsTime() async throws {
    let store = try makeFixture().store
    store.toastDuration = .milliseconds(1)
    store.showToast("Copied")
    #expect(store.toast == "Copied")

    await store.toastTask?.value

    #expect(store.toast == nil)
    #expect(store.toastTask == nil)
  }
}
