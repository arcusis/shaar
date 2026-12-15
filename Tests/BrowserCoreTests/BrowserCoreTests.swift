// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserTestSupport
import Foundation
import Testing

@testable import BrowserCore

private func openTab(_ address: String, in session: inout BrowserSession) throws -> UUID {
  let id = session.open(try #require(URL(string: address)))
  return try #require(id)
}

@Test func switchingSpacesPreservesTabIdentityAndSelection() throws {
  var session = BrowserSession.fresh()
  let personal = session.selectedSpaceID
  let first = try openTab("https://example.com/personal", in: &session)
  session.cycleSpace(by: 1)
  let work = session.selectedSpaceID
  let second = try openTab("https://example.com/work", in: &session)
  #expect(session.spaces[0].profileID != session.spaces[1].profileID)
  for _ in 0..<20 {
    session.selectSpace(personal)
    #expect(session.selectedSpace.selectedTabID == first)
    session.selectSpace(work)
    #expect(session.selectedSpace.selectedTabID == second)
  }
  #expect(session.spaces.flatMap(\.tabs).count == 2)
}

@Test func nativeEventsUpdateAndCloseInactiveTabsWithoutSwitchingAccounts() throws {
  var session = BrowserSession.fresh()
  let firstSpace = session.selectedSpaceID
  let firstProfile = session.selectedSpace.profileID
  let tab = try openTab("https://example.com", in: &session)
  session.cycleSpace(by: 1)
  let selected = session.selectedSpace
  let updated = session.updateTab(
    tab, url: URL(string: "https://example.com/redirect")!, title: "Signed in")
  #expect(updated)
  #expect(session.selectedSpace == selected)
  #expect(session.spaces.first { $0.id == firstSpace }?.profileID == firstProfile)
  #expect(session.spaces.first { $0.id == firstSpace }?.tabs.first?.title == "Signed in")
  let before = session
  let unsafe = session.updateTab(tab, url: URL(string: "javascript:alert(1)")!, title: "Unsafe")
  #expect(!unsafe)
  #expect(session == before)
  session.closeTab(tab)
  #expect(session.selectedSpace == selected)
  #expect(session.spaces.first { $0.id == firstSpace }?.tabs.isEmpty == true)
  try session.validate()
}

@Test func nativePopupStaysWithOpenerSpaceAndRejectsUnknownProfiles() throws {
  var session = BrowserSession.fresh()
  let openerSpace = session.selectedSpaceID
  let profile = session.selectedSpace.profileID
  let opener = try openTab("https://example.com", in: &session)
  session.addSpace(name: "Shared project", sharingProfile: profile)
  let sharedSpace = session.selectedSpaceID
  let popup = BrowserTab(url: URL(string: "about:blank")!)
  let accepted = session.insertNativeTab(
    popup, profileID: profile, openerID: opener, foreground: false)
  #expect(accepted == openerSpace)
  #expect(session.selectedSpaceID == sharedSpace)
  #expect(session.spaces.first { $0.id == openerSpace }?.tabs.contains(popup) == true)
  let before = session
  let duplicate = session.insertNativeTab(
    popup, profileID: profile, openerID: opener, foreground: true)
  let foreign = session.insertNativeTab(
    BrowserTab(url: URL(string: "https://example.com")!), profileID: UUID(), openerID: nil,
    foreground: true)
  #expect(duplicate == nil && foreign == nil)
  #expect(session == before)
  try session.validate()
}

@Test func nativeTabWithUnknownFolderDoesNotInvalidateSession() throws {
  var session = BrowserSession.fresh()
  let before = session
  let tab = BrowserTab(
    url: URL(string: "https://example.com")!, isPinned: true, folderID: UUID())

  let inserted = session.insertNativeTab(
    tab, profileID: session.selectedSpace.profileID, openerID: nil, foreground: true)

  #expect(inserted == nil)
  #expect(session == before)
  try session.validate()
}

@Test func selectedFavoriteValidationScalesWithFavoritePages() throws {
  let count = 1_000
  let profile = BrowserProfile(name: "Shared")
  let favorites = (0..<count).map { _ in
    BrowserFavorite(profileID: profile.id, originalURL: URL(string: "https://example.com")!)
  }
  let pages = favorites.map {
    BrowserFavoritePage(
      favoriteID: $0.id, tab: BrowserTab(url: URL(string: "https://example.com")!))
  }
  let spaces = favorites.enumerated().map { index, favorite in
    BrowserSpace(
      profileID: profile.id, name: "Space \(index)", symbol: "square.stack", tint: .ocean,
      selectedFavoriteID: favorite.id)
  }
  let session = try BrowserSession(
    profiles: [profile], spaces: spaces, selectedSpaceID: spaces[0].id,
    favorites: favorites, favoritePages: pages)
  let favoritePageIDs = pages.map(\.favoriteID)
  let clock = ContinuousClock()
  let oldLookup = clock.measure {
    for _ in 0..<5 {
      for space in spaces { _ = favoritePageIDs.contains(space.selectedFavoriteID!) }
    }
  }
  let validation = try clock.measure { for _ in 0..<5 { try session.validate() } }
  let oldSeconds =
    Double(oldLookup.components.seconds)
    + Double(oldLookup.components.attoseconds) / 1e18
  let validationSeconds =
    Double(validation.components.seconds)
    + Double(validation.components.attoseconds) / 1e18
  print("selectedFavoriteValidationBenchmark: old lookup \(oldLookup), validation \(validation)")
  if BrowserTestEnvironment.assertsSpeedupRatios {
    #expect(validationSeconds * 2 < oldSeconds)
  }
}

@Test func favoritePageValidationScalesWithFavoritePagesAndSpaces() throws {
  let count = 1_000
  let profiles = (0..<count).map { BrowserProfile(name: "Profile \($0)") }
  let spaces = profiles.enumerated().map { index, profile in
    BrowserSpace(
      profileID: profile.id, name: "Space \(index)", symbol: "square.stack", tint: .ocean)
  }
  let favorites = profiles.map {
    BrowserFavorite(profileID: $0.id, originalURL: URL(string: "https://example.com")!)
  }
  let pages = favorites.map {
    BrowserFavoritePage(
      favoriteID: $0.id, tab: BrowserTab(url: URL(string: "https://example.com")!))
  }
  let session = try BrowserSession(
    profiles: profiles, spaces: spaces, selectedSpaceID: spaces[0].id,
    favorites: favorites, favoritePages: pages)
  let clock = ContinuousClock()
  let oldLookupDuration = clock.measure {
    for _ in 0..<5 {
      for favorite in favorites { _ = spaces.contains { $0.profileID == favorite.profileID } }
    }
  }
  let validationDuration = try clock.measure { for _ in 0..<5 { try session.validate() } }
  let oldSeconds =
    Double(oldLookupDuration.components.seconds)
    + Double(oldLookupDuration.components.attoseconds) / 1e18
  let validationSeconds =
    Double(validationDuration.components.seconds)
    + Double(validationDuration.components.attoseconds) / 1e18
  print(
    "favoritePageValidationBenchmark: old lookup \(oldLookupDuration), validation \(validationDuration)"
  )
  if BrowserTestEnvironment.assertsSpeedupRatios {
    #expect(validationSeconds * 2 < oldSeconds)
  }
}

@Test func profileSharingIsExplicitAndNewSpacesDefaultToNewProfiles() throws {
  var session = BrowserSession.fresh()
  let initialProfile = session.selectedSpace.profileID
  session.addSpace(name: "Project", sharingProfile: initialProfile)
  #expect(session.selectedSpace.profileID == initialProfile)
  #expect(session.profiles.count == 2)
  session.addSpace(name: "Separate account")
  #expect(session.selectedSpace.profileID != initialProfile)
  #expect(session.profiles.count == 3)
  let before = session
  let empty = session.addSpace(name: " ")
  let invalid = session.addSpace(name: "Invalid", sharingProfile: UUID())
  #expect(empty == nil)
  #expect(invalid == nil)
  #expect(session == before)
}

@Test func selectingCrossSpaceResultDoesNotDuplicateTab() throws {
  var session = BrowserSession.fresh()
  let personal = session.selectedSpaceID
  let tab = try openTab("https://example.com", in: &session)
  session.cycleSpace(by: 1)
  let result = try #require(CommandSearch.results(for: "example", in: session).first)
  #expect(result.action == .tab(space: personal, tab: tab))
  session.selectTab(tab, in: personal)
  #expect(session.selectedSpaceID == personal)
  #expect(session.selectedSpace.selectedTabID == tab)
  #expect(session.spaces.flatMap(\.tabs).count == 1)
}

@Test func closingTabsSelectsNeighborAndNeverChangesOtherSpaces() throws {
  var session = BrowserSession.fresh()
  let first = try openTab("https://example.com/1", in: &session)
  let second = try openTab("https://example.com/2", in: &session)
  let third = try openTab("https://example.com/3", in: &session)
  let otherSpace = session.spaces[1]
  session.closeTab(first)
  #expect(session.selectedSpace.selectedTabID == third)
  session.closeTab(third)
  #expect(session.selectedSpace.selectedTabID == second)
  session.closeTab(second)
  #expect(session.selectedSpace.tabs.isEmpty)
  #expect(session.selectedSpace.selectedTabID == nil)
  #expect(session.spaces[1] == otherSpace)
}

@Test func sessionRoundTripPreservesProfileAssignmentsPinsAndSelection() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = SessionFile(url: directory.appending(path: "session.json"))
  #expect(try file.load() == nil)
  var session = BrowserSession.fresh()
  let tab = try openTab("https://example.com", in: &session)
  session.togglePin(tab)
  session.cycleSpace(by: 1)
  try file.save(session)
  #expect(try file.load() == session)
  let attributes = try FileManager.default.attributesOfItem(atPath: file.url.path)
  #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func malformedOrFutureSessionsFailAtDecodeBoundary() throws {
  let valid = try JSONEncoder().encode(BrowserSession.fresh())
  var object = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
  object["version"] = 99
  let future = try JSONSerialization.data(withJSONObject: object)
  #expect(throws: SessionError.unsupportedVersion) {
    try JSONDecoder().decode(BrowserSession.self, from: future)
  }
  object["version"] = 1
  object["selectedSpaceID"] = UUID().uuidString
  let broken = try JSONSerialization.data(withJSONObject: object)
  #expect(throws: SessionError.invalidState) {
    try JSONDecoder().decode(BrowserSession.self, from: broken)
  }
}

@Test func profilesAndTabsCannotBeOrphanedOrDuplicated() throws {
  let profile = BrowserProfile(name: "Work")
  let tab = BrowserTab(url: URL(string: "https://example.com")!)
  let orphan = BrowserSpace(profileID: UUID(), name: "Orphan", symbol: "house", tint: .ocean)
  #expect(throws: SessionError.invalidState) {
    try BrowserSession(profiles: [profile], spaces: [orphan], selectedSpaceID: orphan.id)
  }
  let duplicated = BrowserSpace(
    profileID: profile.id, name: "Work", symbol: "briefcase", tint: .ocean, tabs: [tab, tab]
  )
  #expect(throws: SessionError.invalidState) {
    try BrowserSession(profiles: [profile], spaces: [duplicated], selectedSpaceID: duplicated.id)
  }
}

@Test func navigationInputDistinguishesURLsSearchAndUnsupportedSchemes() throws {
  #expect(
    NavigationInput.destination(for: " example.com/path ")?.absoluteString
      == "https://example.com/path")
  #expect(
    NavigationInput.destination(for: "http://localhost:3000")?.absoluteString
      == "http://localhost:3000")
  let search = try #require(NavigationInput.destination(for: "SwiftUI & AppKit"))
  let parts = try #require(URLComponents(url: search, resolvingAgainstBaseURL: false))
  #expect(parts.queryItems?.first?.value == "SwiftUI & AppKit")
  for input in [
    "", " ", "javascript:alert(1)", "data:text/html,hello", "file:///etc/passwd", "custom://host",
  ] {
    #expect(NavigationInput.destination(for: input) == nil)
  }
}

@Test func navigationRejectsEmbeddedHTTPAuthenticationCredentials() {
  for address in ["https://alice:secret@example.com/", "http://alice@example.com/"] {
    let url = URL(string: address)!
    #expect(!NavigationInput.isWebURL(url))
    #expect(NavigationInput.address(for: address) == nil)
    #expect(NavigationInput.destination(for: address) == nil)
  }
  #expect(NavigationInput.address(for: "https://example.com/alice@home") != nil)
}

@Test func navigationInputRecognizesLocalhostWithQueryOrFragment() {
  #expect(
    NavigationInput.destination(for: "localhost?view=1")?.absoluteString
      == "https://localhost?view=1")
  #expect(
    NavigationInput.destination(for: "localhost#section")?.absoluteString
      == "https://localhost#section")
}

@Test func commandResultsAlwaysKeepNavigationAvailable() {
  var session = BrowserSession.fresh()
  for index in 0..<20 { session.open(URL(string: "https://example.com/\(index)")!) }
  let results = CommandSearch.results(for: "example.com", in: session)
  #expect(results.count == 10)
  #expect(results.first?.action == .open(URL(string: "https://example.com")!))
}

@Test func editingSpaceAppearancePreservesProfileAndTabIdentity() throws {
  var session = BrowserSession.fresh()
  let id = session.selectedSpaceID
  let profile = session.selectedSpace.profileID
  let tab = try openTab("https://example.com", in: &session)
  session.togglePin(tab)
  let updated = session.updateSpace(id, name: "  Project  ", tint: .forest)
  #expect(updated)
  #expect(session.selectedSpace.name == "Project")
  #expect(session.selectedSpace.tint == .forest)
  #expect(session.selectedSpace.profileID == profile)
  #expect(session.selectedSpace.selectedTabID == tab)
  #expect(session.selectedSpace.selectedTab?.isPinned == true)
  let before = session
  let empty = session.updateSpace(id, name: " ", tint: .rose)
  let missing = session.updateSpace(UUID(), name: "Missing", tint: .rose)
  #expect(!empty && !missing)
  #expect(session == before)
}

@Test func removingSpaceKeepsProfilesAndOtherSpacesIntact() throws {
  var session = BrowserSession.fresh()
  let id = session.selectedSpaceID
  let profile = session.selectedSpace.profileID
  _ = try openTab("https://example.com", in: &session)
  let other = session.spaces[1]
  let removed = session.removeSpace(id)
  #expect(removed)
  #expect(session.spaces == [other])
  #expect(session.selectedSpaceID == other.id)
  #expect(session.profiles.contains { $0.id == profile })
  let before = session
  let last = session.removeSpace(other.id)
  #expect(!last)
  #expect(session == before)
  try session.validate()
}

@Test func removingInactiveSpaceDoesNotChangeActiveSelection() throws {
  var session = BrowserSession.fresh()
  let selected = session.selectedSpaceID
  let tab = try openTab("https://example.com", in: &session)
  session.removeSpace(session.spaces[1].id)
  #expect(session.selectedSpaceID == selected)
  #expect(session.selectedSpace.selectedTabID == tab)
}
