// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

extension BrowserStore {
  var canReopenClosedTab: Bool {
    mayUseClosedTabs(in: session.selectedSpaceID)
      && !session.recentlyClosedTabs(in: session.selectedSpaceID).isEmpty
  }

  func showRecentlyClosed() {
    guard sheet == nil else { return }
    dismissCommand()
    dismissPageFind()
    engine?.dismissExtensionList()
    sheet = .recentlyClosed(spaceID: session.selectedSpaceID)
  }

  /// Called right after a tab of the session was closed.
  func archiveClosedTab(_ id: UUID) {
    guard let closed = session.closedTabs.last, closed.id == id else { return }
    closedTabArchive?.record(closed)
    historyChanged(ofProfile: closed.profileID)
  }

  private func mayUseClosedTabs(in spaceID: UUID) -> Bool {
    guard session.selectedSpaceID == spaceID else { return false }
    if case .recentlyClosed(let owner) = sheet { return owner == spaceID }
    return sheet == nil
  }

  @discardableResult
  func reopenLastClosedTab() -> Bool {
    guard let entry = session.recentlyClosedTabs(in: session.selectedSpaceID).first else {
      return false
    }
    return reopenClosedTab(entry.id, in: session.selectedSpaceID)
  }

  @discardableResult
  func reopenClosedTab(_ id: UUID, in spaceID: UUID) -> Bool {
    guard mayUseClosedTabs(in: spaceID), session.reopenClosedTab(id, in: spaceID) != nil
    else { return false }
    finishReopening(id)
    return true
  }

  /// Puts a tab from the archive back into its Space, whichever Space is selected.
  @discardableResult
  func reopenClosedTab(_ archived: ArchivedTab) -> Bool {
    guard sheet == nil, session.page(forTabID: archived.id) == nil,
      session.reopen(archived.closed) != nil
    else { return false }
    finishReopening(archived.id)
    return true
  }

  private func finishReopening(_ id: UUID) {
    closedTabArchive?.remove(id)
    dismissCommand()
    dismissPageFind()
    engine?.dismissExtensionList()
    if case .recentlyClosed = sheet { sheet = nil }
    save()
  }

  @discardableResult
  func clearClosedTabs(in spaceID: UUID) -> Bool {
    guard mayUseClosedTabs(in: spaceID), session.clearClosedTabs(in: spaceID) else { return false }
    closedTabArchive?.remove(spaceID: spaceID)
    save()
    return true
  }
}
