// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The name being typed in the sidebar, of a folder or of a tab.
struct SidebarNameDraft: Equatable {
  enum Route: Hashable {
    case folder(FolderEditorRoute, SidebarSection)
    case tab(spaceID: UUID, tabID: UUID)
  }

  let route: Route
  var name: String

  init(folder route: FolderEditorRoute, section: SidebarSection = .pinned) {
    self.route = .folder(route, section)
    name = ShellL10n.string("Untitled")
  }

  init(tab: BrowserTab, spaceID: UUID) {
    route = .tab(spaceID: spaceID, tabID: tab.id)
    name = tab.displayName
  }

  var spaceID: UUID {
    switch route {
    case .folder(let route, _): route.spaceID
    case .tab(let spaceID, _): spaceID
    }
  }

  var editingFolderID: UUID? {
    guard case .folder(.edit(_, let folder), _) = route else { return nil }
    return folder
  }

  var editingTabID: UUID? {
    guard case .tab(_, let tab) = route else { return nil }
    return tab
  }

  var cancelAccessibilityLabel: String {
    if case .folder(.create, _) = route { return ShellL10n.string("Cancel new folder") }
    return ShellL10n.string("Cancel")
  }

  var fieldAccessibilityLabel: String {
    editingTabID == nil ? PanelsL10n.string("Folder name") : ShellL10n.string("Tab name")
  }

  /// Whether this names a new folder of a section, inside the given folder or outside all of them.
  func createsFolder(in section: SidebarSection, parentID: UUID?) -> Bool {
    route == .folder(.create(spaceID: spaceID, parentID: parentID), section)
  }

  func isValid(in session: BrowserSession) -> Bool {
    switch route {
    case .folder(.create(let space, let parent?), let section):
      space == session.selectedSpaceID
        && session.selectedSpace.folders.contains { $0.id == parent && $0.section == section }
    case .folder(let route, _): route.matches(session)
    case .tab(let spaceID, let tabID):
      session.selectedSpaceID == spaceID
        && session.selectedSpace.tabs.contains { $0.id == tabID }
    }
  }
}

/// Lets rows and menus name a folder or a tab. The sidebar shows the draft as state of the view:
/// the field gets the keyboard only when it is asked for in the same step that opens it.
/// It holds bindings and not the views, which would keep a closed window and its store.
@MainActor
final class SidebarNameDrafts {
  /// The draft as it is now. A row or a binding can still have the one that was drawn last.
  private(set) var current: SidebarNameDraft?
  var shown: Binding<SidebarNameDraft?>?
  var focus: FocusState<SidebarNameDraft.Route?>.Binding?

  init(_ draft: SidebarNameDraft? = nil) { current = draft }

  func begin(_ draft: SidebarNameDraft) { show(draft) }

  /// The field can write once more after it has ended. That must not open it again.
  func rename(_ name: String) {
    current?.name = name
    shown?.wrappedValue = current
  }

  func end() { show(nil) }

  private func show(_ draft: SidebarNameDraft?) {
    current = draft
    shown?.wrappedValue = draft
    focus?.wrappedValue = draft?.route
  }

  func begin(parentID: UUID?, section: SidebarSection? = nil, in session: BrowserSession) {
    let route = FolderEditorRoute.create(spaceID: session.selectedSpaceID, parentID: parentID)
    let parent = session.selectedSpace.folders.first { $0.id == parentID }
    let draft = SidebarNameDraft(folder: route, section: section ?? parent?.section ?? .pinned)
    guard draft.isValid(in: session) else { return }
    begin(draft)
  }
}
