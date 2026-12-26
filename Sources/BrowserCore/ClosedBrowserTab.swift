// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A recovery snapshot, not a suspended document or reusable engine tab identity.
public struct ClosedBrowserTab: Codable, Equatable, Identifiable, Sendable {
  public var id: UUID { tab.id }
  public let tab: BrowserTab
  public let spaceID: UUID
  public let profileID: UUID
  public let index: Int

  public var recoveryTitle: String {
    tab.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? tab.url.host() ?? tab.url.absoluteString : tab.displayName
  }

  public init(tab: BrowserTab, spaceID: UUID, profileID: UUID, index: Int) {
    self.tab = tab
    self.spaceID = spaceID
    self.profileID = profileID
    self.index = index
  }
}

extension BrowserSession {
  /// The workspace is written as a whole at every change, so it keeps only the newest ones.
  /// `ClosedTabArchive` keeps the rest.
  public static let closedTabLimitPerSpace = 25

  public func recentlyClosedTabs(in spaceID: UUID) -> [ClosedBrowserTab] {
    closedTabs.reversed().filter { $0.spaceID == spaceID }
  }

  /// Fresh IDs keep delayed native-close callbacks from deleting a reopened tab.
  @discardableResult
  public mutating func reopenClosedTab(_ id: UUID, in spaceID: UUID) -> UUID? {
    guard selectedSpaceID == spaceID,
      let entry = closedTabs.first(where: { $0.id == id && $0.spaceID == spaceID })
    else { return nil }
    return reopen(entry)
  }

  /// Puts a closed tab back into its Space and goes there. If that Space is gone, the tab goes to
  /// the end of another Space of its profile, the selected one first. Nil if there is none.
  @discardableResult
  public mutating func reopen(_ snapshot: ClosedBrowserTab) -> UUID? {
    let candidates = spaces.indices.filter { spaces[$0].profileID == snapshot.profileID }
    guard
      let space = candidates.first(where: { spaces[$0].id == snapshot.spaceID })
        ?? candidates.first(where: { spaces[$0].id == selectedSpaceID }) ?? candidates.first
    else { return nil }
    let isBack = spaces[space].id == snapshot.spaceID
    let folder = snapshot.tab.folderID.flatMap { id in
      spaces[space].folders.first { $0.id == id }
    }
    let tab = BrowserTab(
      url: snapshot.tab.url, title: snapshot.tab.title,
      isPinned: folder?.isPinned ?? (isBack && snapshot.tab.isPinned), folderID: folder?.id,
      keepAlive: snapshot.tab.keepAlive, fileBookmark: snapshot.tab.fileBookmark,
      soundNeedsPress: snapshot.tab.soundNeedsPress, givenName: snapshot.tab.givenName)
    guard Self.canHoldTab(tab) else { return nil }
    let end = spaces[space].tabs.count
    spaces[space].tabs.insert(tab, at: isBack ? max(0, min(snapshot.index, end)) : end)
    spaces[space].selectedTabID = tab.id
    spaces[space].selectedFavoriteID = nil
    spaces[space].expandFolderPath(folder?.id)
    selectedSpaceID = spaces[space].id
    closedTabs.removeAll { $0.id == snapshot.id }
    return tab.id
  }

  @discardableResult
  public mutating func clearClosedTabs(in spaceID: UUID) -> Bool {
    guard selectedSpaceID == spaceID, closedTabs.contains(where: { $0.spaceID == spaceID })
    else { return false }
    closedTabs.removeAll { $0.spaceID == spaceID }
    return true
  }
}
