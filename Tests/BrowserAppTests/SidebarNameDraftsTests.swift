// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

/// A field is still seen for a moment after its draft has ended.
@Suite @MainActor
struct SidebarNameDraftsTests {
  private let space = UUID()

  private func draft(inside folder: UUID? = nil) -> SidebarNameDraft {
    SidebarNameDraft(folder: .create(spaceID: space, parentID: folder))
  }

  @Test func aFieldThatGoesKeepsTheNameThatWasTyped() {
    let drafts = SidebarNameDrafts()
    let shown = draft()
    drafts.begin(shown)
    drafts.rename(shown, to: "Ideas")
    #expect(drafts.name(of: shown) == "Ideas")
    drafts.end()
    #expect(drafts.current == nil)
    #expect(drafts.name(of: shown) == "Ideas")
  }

  @Test func aFieldThatGoesNamesNothingAnyMore() {
    let drafts = SidebarNameDrafts()
    let (first, second) = (draft(), draft(inside: UUID()))
    drafts.begin(first)
    drafts.rename(first, to: "Ideas")
    drafts.begin(second)
    drafts.rename(first, to: "Late")
    #expect(drafts.name(of: first) == "Ideas")
    #expect(drafts.current == second)
    drafts.end()
    drafts.rename(second, to: "Late")
    #expect(drafts.current == nil)
  }

  @Test func onlyTheFieldOfANewFolderHasARowOfItsOwn() {
    let tab = BrowserTab(url: URL(string: "https://site.example")!)
    #expect(draft().newFolder == draft().route)
    #expect(
      SidebarNameDraft(folder: .edit(spaceID: space, folderID: UUID())).newFolder == nil)
    #expect(SidebarNameDraft(tab: tab, spaceID: space).newFolder == nil)
  }
}
