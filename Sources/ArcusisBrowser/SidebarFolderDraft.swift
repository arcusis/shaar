// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct SidebarFolderDraft: Equatable {
  let route: FolderEditorRoute
  let section: SidebarSection
  var name = ShellL10n.string("Untitled")

  init(route: FolderEditorRoute, section: SidebarSection = .pinned) {
    self.route = route
    self.section = section
  }

  /// Tells the name field of one draft from the field of the next one.
  struct Place: Hashable {
    let route: FolderEditorRoute
    let section: SidebarSection
  }

  var place: Place { Place(route: route, section: section) }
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

/// Lets rows and menus name a folder. The sidebar shows the draft as state of the view: the field
/// gets the keyboard only when it is asked for in the same step that opens it.
/// It holds bindings and not the views, which would keep a closed window and its store.
@MainActor
final class SidebarFolderDrafts {
  /// The draft as it is now. A row or a binding can still have the one that was drawn last.
  private(set) var current: SidebarFolderDraft?
  var shown: Binding<SidebarFolderDraft?>?
  var focus: FocusState<SidebarFolderDraft.Place?>.Binding?

  init(_ draft: SidebarFolderDraft? = nil) { current = draft }

  func begin(_ draft: SidebarFolderDraft) { show(draft) }

  /// The field can write once more after it has ended. That must not open it again.
  func rename(_ name: String) {
    current?.name = name
    shown?.wrappedValue = current
  }

  func end() { show(nil) }

  private func show(_ draft: SidebarFolderDraft?) {
    current = draft
    shown?.wrappedValue = draft
    focus?.wrappedValue = draft?.place
  }

  func begin(parentID: UUID?, section: SidebarSection = .pinned, in session: BrowserSession) {
    let route = FolderEditorRoute.create(spaceID: session.selectedSpaceID, parentID: parentID)
    guard route.matches(session) else { return }
    begin(SidebarFolderDraft(route: route, section: section))
  }
}
