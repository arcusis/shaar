// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

extension BrowserStore {
  @discardableResult
  func moveTab(
    _ id: UUID, from source: UUID, to destination: UUID, before target: UUID? = nil,
    pinned: Bool? = nil, folderID: UUID? = nil
  ) -> Bool {
    guard sheet == nil, keepsPages || pinned != true else { return false }
    if let origin = session.spaces.first(where: { $0.id == source }),
      let targetSpace = session.spaces.first(where: { $0.id == destination }),
      origin.profileID != targetSpace.profileID
    {
      sidebarNotice = ShellL10n.string("Tabs can move only between spaces sharing a profile.")
      return false
    }
    let icon = favicon(forPage: id)
    guard
      session.moveTab(
        id, from: source, to: destination, before: target, pinned: pinned, folderID: folderID)
    else {
      return false
    }
    sidebarNotice = nil
    save()
    carryFavicon(icon, toTab: id)
    return true
  }

  @discardableResult
  func moveTabOutsideFolder(_ id: UUID, in spaceID: UUID) -> Bool {
    guard let space = session.spaces.first(where: { $0.id == spaceID }),
      let tab = space.tabs.first(where: { $0.id == id }), tab.folderID != nil
    else { return false }
    return moveTab(id, from: spaceID, to: spaceID, pinned: tab.isPinned)
  }

  func setSidebarNotice(_ notice: String?) {
    sidebarNotice = notice
  }

  @discardableResult
  func moveSplitMemberToFolder(_ id: UUID, in space: UUID, folderID: UUID) -> Bool {
    guard
      let tab = session.spaces.first(where: { $0.id == space })?
        .tabs.first(where: { $0.id == id }),
      tab.folderID != folderID
    else { return false }
    return moveTab(id, from: space, to: space, folderID: folderID)
  }

  @discardableResult
  func acceptSidebarDrop(
    _ item: SidebarTransfer, into space: UUID, before targetTab: UUID? = nil,
    pinned: Bool? = nil, beforeSpace: UUID? = nil, folderID: UUID? = nil, beforeFolder: UUID? = nil
  ) -> Bool {
    guard sheet == nil, !commandIsOpen, keepsPages || pinned != true,
      session.spaces.contains(where: { $0.id == space })
    else { return false }
    switch item {
    case .tab(let sessionID, let source, let tab):
      if sessionID != dragSessionID {
        if isPrivate {
          sidebarNotice = ShellL10n.string("Tabs cannot move to or from a private window.")
          return false
        }
        guard
          onTransferTabFromAnotherWindow?(
            sessionID, tab, source, space, targetTab, pinned, folderID) == true
        else { return false }
        tabDrag = nil
        return true
      }
      guard
        moveTab(
          tab, from: source, to: space, before: targetTab, pinned: pinned, folderID: folderID)
      else { return false }
      tabDrag = nil
      return true
    case .split(let sessionID, let source, let split):
      guard sessionID == dragSessionID else { return false }
      if let origin = session.spaces.first(where: { $0.id == source }),
        let target = session.spaces.first(where: { $0.id == space }),
        origin.profileID != target.profileID
      {
        sidebarNotice = ShellL10n.string(
          "Split stacks can move only between spaces sharing a profile.")
        return false
      }
      guard
        session.moveSplit(
          split, from: source, to: space, before: targetTab, pinned: pinned, folderID: folderID)
      else { return false }
      sidebarNotice = nil
      tabDrag = nil
      save()
      return true
    case .favorite(let payload):
      if acceptsFavoriteDrag(payload, in: session.selectedSpaceID),
        let target = session.spaces.first(where: { $0.id == space }),
        target.profileID != payload.profileID
      {
        sidebarNotice = ShellL10n.string(
          "Favorites can move only between spaces sharing a profile.")
        return false
      }
      guard acceptsFavoriteDrag(payload, in: space, requiresSelectedSpace: false) else {
        return false
      }
      guard
        restoreFavoriteAsTab(
          payload.favoriteID, in: space, before: targetTab, pinned: pinned ?? false,
          folderID: folderID)
      else { return false }
      sidebarNotice = nil
      return true
    case .url(let url):
      guard NavigationInput.isWebURL(url) else { return false }
      var draft = session
      let selectedSpaceID = draft.selectedSpaceID
      draft.selectSpace(space)
      guard let tab = draft.open(url) else { return false }
      let moved = draft.moveTab(
        tab, from: space, to: space, before: targetTab, pinned: pinned, folderID: folderID)
      guard moved || (targetTab == nil && folderID == nil && pinned != true) else { return false }
      draft.selectSpace(selectedSpaceID)
      session = draft
      save()
      return true
    case .space(let sessionID, let id):
      guard sessionID == dragSessionID, targetTab == nil, pinned == nil, folderID == nil,
        beforeFolder == nil
      else { return false }
      return moveSpace(id, before: beforeSpace)
    case .folder(let sessionID, let source, let folder):
      guard sessionID == dragSessionID, targetTab == nil else { return false }
      return moveFolder(
        folder, from: source, to: space, parentID: folderID, before: beforeFolder, pinned: pinned)
    }
  }
}
