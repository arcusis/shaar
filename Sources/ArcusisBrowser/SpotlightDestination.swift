// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import CoreSpotlight
import Foundation

/// Activity payloads carry only identities. The live workspace decides what can be opened.
struct SpotlightDestination: Hashable, Sendable {
  enum Kind: String, Sendable { case space, favorite, tab, pin }

  static let root = "shaar"
  let profileID: UUID
  let kind: Kind
  let id: UUID
  let spaceID: UUID?

  var profileDomain: String { "\(Self.root).\(profileID)" }
  var space: Self? {
    if kind == .space { return self }
    return spaceID.map { Self(profileID: profileID, kind: .space, id: $0) }
  }
  var domain: String {
    guard let space else { return profileDomain }
    return "\(profileDomain).\(space.id)"
  }
  var identifier: String {
    "\(profileDomain).\(kind.rawValue).\(id)" + (spaceID.map { ".\($0)" } ?? "")
  }

  init(profileID: UUID, kind: Kind, id: UUID, spaceID: UUID? = nil) {
    self.profileID = profileID
    self.kind = kind
    self.id = id
    self.spaceID = spaceID
  }

  init(_ space: BrowserSpace) {
    self.init(profileID: space.profileID, kind: .space, id: space.id)
  }

  init(_ favorite: BrowserFavorite) {
    self.init(profileID: favorite.profileID, kind: .favorite, id: favorite.id)
  }

  init?(_ activity: NSUserActivity) {
    guard activity.activityType == CSSearchableItemActionType,
      let value = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
      value.utf8.count <= 128
    else { return nil }
    let parts = value.components(separatedBy: ".")
    guard parts.count >= 4, parts[0] == Self.root,
      let profileID = UUID(uuidString: parts[1]), let kind = Kind(rawValue: parts[2]),
      let id = UUID(uuidString: parts[3])
    else { return nil }
    if kind == .pin || kind == .tab {
      guard parts.count == 5, let spaceID = UUID(uuidString: parts[4]) else { return nil }
      self.init(profileID: profileID, kind: kind, id: id, spaceID: spaceID)
    } else {
      guard parts.count == 4 else { return nil }
      self.init(profileID: profileID, kind: kind, id: id)
    }
  }

  /// Ordinary tabs have one owner. Shared definitions can open in any normal window,
  /// including a new one when the last window has closed.
  func route(in workspace: BrowserWorkspace) -> (windowID: UUID?, spaceID: UUID)? {
    let spaces = workspace.catalog.spaces.filter { $0.profileID == profileID }
    let focused = workspace.focusedWindowID.flatMap(workspace.window)
    if kind == .favorite {
      guard
        let favorite = workspace.catalog.favorites.first(where: {
          $0.id == id && $0.profileID == profileID
        }), NavigationInput.isWebURL(favorite.originalURL), let first = spaces.first
      else { return nil }
      let window =
        focused?.session.selectedSpace.profileID == profileID
        ? focused : workspace.windows.first { $0.session.selectedSpace.profileID == profileID }
      return (window?.id ?? focused?.id, window?.session.selectedSpaceID ?? first.id)
    }
    guard let space = spaces.first(where: { $0.id == self.space?.id }) else { return nil }
    if kind == .tab {
      guard
        let owner = workspace.windows.first(where: { window in
          window.session.spaces.first { $0.id == space.id }?.tabs.contains {
            $0.id == id && !$0.isPinned && NavigationInput.isWebURL($0.url)
          } == true
        })
      else { return nil }
      return (owner.id, space.id)
    }
    if kind == .pin
      && !space.tabs.contains(where: { $0.id == id && NavigationInput.isWebURL($0.url) })
    {
      return nil
    }
    let window =
      focused?.session.selectedSpaceID == space.id
      ? focused : workspace.windows.first { $0.session.selectedSpaceID == space.id }
    return (window?.id ?? focused?.id, space.id)
  }

  @MainActor
  func select(in store: BrowserStore, spaceID: UUID, pins: [WorkspacePinReference] = []) -> Bool {
    guard !store.isPrivate, store.sheet == nil,
      store.session.spaces.contains(where: { $0.id == spaceID && $0.profileID == profileID })
    else { return false }
    switch kind {
    case .space:
      store.perform(.space(spaceID))
    case .favorite:
      store.perform(.space(spaceID))
      return store.selectFavorite(id)
    case .tab, .pin:
      let tabID = kind == .pin ? pins.first { $0.pinID == id }?.tabID : id
      guard let tabID,
        let space = store.session.spaces.first(where: { $0.id == spaceID }),
        space.tabs.contains(where: { $0.id == tabID && $0.isPinned == (kind == .pin) })
      else { return false }
      store.perform(.tab(space: spaceID, tab: tabID))
    }
    return true
  }
}
