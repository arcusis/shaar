// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

extension BrowserStore {
  /// Where a new folder goes when nothing else says so.
  var newFolderSection: SidebarSection { keepsPages ? .pinned : .today }

  /// Whether another tab that is held over this one makes a folder of both.
  func makesFolder(from tab: BrowserTab) -> Bool {
    tab.isPinned || tab.folderID != nil || !keepsPages
  }

  @discardableResult
  func createFolderFromDrop(_ item: SidebarTransfer, onto target: UUID, name: String) -> UUID? {
    guard sheet == nil, !commandIsOpen,
      case .tab(let token, let source, let tab) = item, token == dragSessionID,
      source == session.selectedSpaceID, tab != target,
      let first = session.selectedSpace.tabs.first(where: { $0.id == target }),
      makesFolder(from: first),
      session.selectedSpace.tabs.contains(where: { $0.id == tab }),
      !session.selectedSpace.splits.contains(where: { $0.tabIDs.contains(target) })
    else { return nil }
    var draft = session
    guard
      let folder = draft.addFolder(
        name: name, in: source, section: first.isPinned ? .pinned : .today, parentID: first.folderID
      ),
      draft.moveTab(target, from: source, to: source, folderID: folder),
      draft.moveTab(tab, from: source, to: source, folderID: folder)
    else { return nil }
    session = draft
    tabDrag = nil
    save()
    return folder
  }

  func showFolderEditor(_ route: FolderEditorRoute) {
    guard sheet == nil, route.matches(session) else { return }
    dismissCommand()
    dismissPageFind()
    engine?.dismissExtensionList()
    sheet = .folder(route)
  }

  private func mayEditFolders(in space: UUID) -> Bool {
    guard session.selectedSpaceID == space else { return false }
    if case .folder(let route) = sheet { return route.spaceID == space && route.matches(session) }
    return sheet == nil
  }

  @discardableResult
  func createFolder(
    name: String, in space: UUID, section: SidebarSection? = nil, parentID: UUID? = nil
  ) -> UUID? {
    let parent = session.selectedSpace.folders.first { $0.id == parentID }
    let section = section ?? parent?.section ?? newFolderSection
    guard keepsPages || !section.isPinned, mayEditFolders(in: space),
      let id = session.addFolder(name: name, in: space, section: section, parentID: parentID)
    else { return nil }
    save()
    return id
  }

  @discardableResult
  func renameFolder(_ id: UUID, in space: UUID, name: String) -> Bool {
    guard mayEditFolders(in: space), session.renameFolder(id, in: space, name: name) else {
      return false
    }
    save()
    return true
  }

  @discardableResult
  func removeFolder(_ id: UUID, in space: UUID) -> Bool {
    guard mayEditFolders(in: space), session.removeFolder(id, in: space) else { return false }
    save()
    return true
  }

  func toggleFolder(_ id: UUID, in space: UUID) {
    guard sheet == nil, session.selectedSpaceID == space, session.toggleFolder(id, in: space) else {
      return
    }
    save()
  }

  @discardableResult
  func moveFolder(
    _ id: UUID, from source: UUID, to destination: UUID, parentID: UUID? = nil,
    before target: UUID? = nil, pinned: Bool? = nil
  ) -> Bool {
    guard sheet == nil, keepsPages || pinned != true else { return false }
    sidebarNotice = nil
    if let origin = session.spaces.first(where: { $0.id == source }),
      let targetSpace = session.spaces.first(where: { $0.id == destination })
    {
      if origin.profileID != targetSpace.profileID {
        sidebarNotice = ShellL10n.string("Folders can move only between spaces sharing a profile.")
        return false
      }
      if source == destination,
        targetSpace.folderPath(to: parentID).contains(where: { $0.id == id })
      {
        sidebarNotice = ShellL10n.string("A folder cannot be moved inside itself.")
        return false
      }
    }
    guard
      session.moveFolder(
        id, from: source, to: destination, parentID: parentID, before: target, pinned: pinned)
    else { return false }
    save()
    return true
  }
}
