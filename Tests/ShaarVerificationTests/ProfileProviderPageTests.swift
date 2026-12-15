// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser
@testable import ShaarVerification

@MainActor struct ProfileProviderPageTests {
  @Test func cancellationProofAllowsNavigationButRejectsOwnershipChanges() throws {
    var session = BrowserSession.fresh()
    let opened = session.open(URL(string: "https://example.test/before")!)
    let tabID = try #require(opened)
    let before = try BrowserWorkspace(session: session)
    let window = try #require(before.windows.first)
    var navigating = before
    var updated = window.session
    let didUpdate = updated.updateTab(
      tabID, url: URL(string: "https://example.test/after")!, title: "Loaded page")
    #expect(didUpdate)
    try navigating.updateWindow(window.id, session: updated)
    #expect(navigating != before)
    #expect(ProfileOnboardingProbe.preservesProfileOwnership(before: before, after: navigating))

    var reassigned = before
    let other = try #require(session.profiles.first { $0.id != session.selectedSpace.profileID })
    let didReassign = try reassigned.setSpaceProfile(session.selectedSpaceID, to: other.id)
    #expect(didReassign)
    #expect(!ProfileOnboardingProbe.preservesProfileOwnership(before: before, after: reassigned))

    var added = before
    _ = try added.createProfile(name: "Unexpected draft")
    #expect(!ProfileOnboardingProbe.preservesProfileOwnership(before: before, after: added))

    var extraWindow = before
    _ = try extraWindow.addWindow(from: window.id)
    #expect(!ProfileOnboardingProbe.preservesProfileOwnership(before: before, after: extraWindow))
    let twoWindows = extraWindow
    let otherWindow = try #require(
      extraWindow.windows.first { $0.id != extraWindow.focusedWindowID })
    try extraWindow.focusWindow(otherWindow.id)
    #expect(
      !ProfileOnboardingProbe.preservesProfileOwnership(before: twoWindows, after: extraWindow))
  }
}
