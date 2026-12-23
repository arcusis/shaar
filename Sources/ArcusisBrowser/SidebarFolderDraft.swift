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

/// Lets rows and menus name a folder. The sidebar keeps the draft itself, as state of the view: the
/// field gets the keyboard only when it is asked for in the same step that opens it.
/// The closures hold bindings and not the views, which would keep a closed window and its store.
@MainActor
final class SidebarFolderDrafts {
  var set: ((SidebarFolderDraft?) -> Void)?
  var focusName: (() -> Void)?

  func begin(_ draft: SidebarFolderDraft) {
    set?(draft)
    focusName?()
  }

  func begin(parentID: UUID?, section: SidebarSection = .pinned, in session: BrowserSession) {
    let route = FolderEditorRoute.create(spaceID: session.selectedSpaceID, parentID: parentID)
    guard route.matches(session) else { return }
    begin(SidebarFolderDraft(route: route, section: section))
  }
}
