// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

struct SidebarFolderDraft: Equatable {
  let route: FolderEditorRoute
  let section: SidebarSection
  var name = ShellL10n.string("Untitled")

  init(route: FolderEditorRoute, section: SidebarSection = .pinned) {
    self.route = route
    self.section = section
  }

  var spaceID: UUID { route.spaceID }
  var parentID: UUID? {
    guard case .create(_, let parentID) = route else { return nil }
    return parentID
  }

  var editingFolderID: UUID? {
    guard case .edit(_, let folder) = route else { return nil }
    return folder
  }

  var cancelAccessibilityLabel: String {
    editingFolderID == nil ? ShellL10n.string("Cancel new folder") : ShellL10n.string("Cancel")
  }

  func isValid(in session: BrowserSession) -> Bool {
    return route.matches(session)
  }
}

/// The folder that is being named. Rows and menus begin one without the sidebar being drawn again.
@MainActor @Observable
final class SidebarFolderDrafts {
  var current: SidebarFolderDraft?
  /// Changes each time the name field should have the keyboard, also for the same folder.
  private(set) var focusRequests = 0

  init(current: SidebarFolderDraft? = nil) {
    self.current = current
  }

  func begin(_ draft: SidebarFolderDraft) {
    current = draft
    focusRequests += 1
  }

  func begin(parentID: UUID?, section: SidebarSection = .pinned, in session: BrowserSession) {
    let route = FolderEditorRoute.create(spaceID: session.selectedSpaceID, parentID: parentID)
    guard route.matches(session) else { return }
    begin(SidebarFolderDraft(route: route, section: section))
  }
}
