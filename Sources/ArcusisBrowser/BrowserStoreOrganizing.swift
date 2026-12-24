// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// Changes of the sidebar that nobody makes by hand there. They also reach Spaces that are not
/// shown.
extension BrowserStore {
  /// Makes the whole change with one save, however many tabs it is about. Nothing changes while the
  /// window shows a question, which may be about what would be moved.
  func organize(_ change: (inout BrowserSession) -> Bool) -> Bool {
    guard sheet == nil else { return false }
    var draft = session
    guard change(&draft) else { return false }
    guard draft != session else { return true }
    let icons = iconsWithAnotherPlace(in: draft)
    session = draft
    setSidebarNotice(nil)
    save()
    for (tab, icon) in icons { carryFavicon(icon, toTab: tab) }
    return true
  }

  /// The icon of a tab is saved under another name once the tab is pinned or a favorite.
  private func iconsWithAnotherPlace(in draft: BrowserSession) -> [UUID: NSImage] {
    let (before, after) = (Self.places(in: session), Self.places(in: draft))
    let changed = after.filter { before[$0.key] != nil && before[$0.key] != $0.value }
    return changed.keys.reduce(into: [:]) { $0[$1] = favicon(forPage: $1) }
  }

  private enum Place { case tab, pinned, favorite }

  private static func places(in session: BrowserSession) -> [UUID: Place] {
    let tabs = session.spaces.flatMap(\.tabs).map { ($0.id, $0.isPinned ? Place.pinned : .tab) }
    let favorites = session.favoritePages.map { ($0.tab.id, Place.favorite) }
    return Dictionary(tabs + favorites) { first, _ in first }
  }
}
