// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// Where the rows of the sidebar begin.
@Suite(.serialized) @MainActor
struct SidebarFolderIndentTests {
  @Test(arguments: [false, true])
  func aTabStandsFurtherInThanItsFolder(isPinned: Bool) throws {
    let page = UnseenPage(
      BrowserSidebar(store: try Self.store(isPinned: isPinned)),
      size: NSSize(width: BrowserChromeLayout.sidebarWidth, height: 700))
    defer { page.close() }
    func start(of title: String) throws -> CGFloat {
      try #require(page.elements.first { $0.role == .button && $0.text.contains(title) }).frame.minX
    }
    let step = SidebarRowGroup.indentation(1)
    let outside = try start(of: "Outside")
    #expect(try start(of: "Inside") == outside + step)
    #expect(try start(of: "Deeper") == outside + 2 * step)
  }

  static func store(isPinned: Bool) throws -> BrowserStore {
    let outer = BrowserFolder(name: "Outer folder", isPinned: isPinned)
    let inner = BrowserFolder(name: "Inner folder", parentID: outer.id, isPinned: isPinned)
    let tabs = [("Outside", nil), ("Inside", outer.id), ("Deeper", inner.id)].map { title, folder in
      BrowserTab(
        url: URL(string: "https://\(title.lowercased()).example")!, title: title,
        isPinned: isPinned, folderID: folder)
    }
    let profile = BrowserProfile(name: "Work")
    let space = BrowserSpace(
      profileID: profile.id, name: "Work", symbol: "briefcase", tint: .ocean, tabs: tabs,
      selectedTabID: tabs[0].id, folders: [outer, inner])
    return BrowserStore(
      sessionFile: nil,
      session: try BrowserSession(
        profiles: [profile], spaces: [space], selectedSpaceID: space.id))
  }
}
