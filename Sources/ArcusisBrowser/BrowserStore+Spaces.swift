// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

extension BrowserStore {
  @discardableResult
  func moveSpace(_ id: UUID, before target: UUID?) -> Bool {
    guard sheet == nil, session.moveSpace(id, before: target) else { return false }
    sidebarNotice = nil
    save()
    return true
  }

  @discardableResult
  func createSpace(
    name: String, sharingProfile profileID: UUID?, tint: SpaceTint,
    customRGB: SpaceRGBColor? = nil, symbol: String? = nil
  ) -> Bool {
    if isPrivate && profileID != session.selectedSpace.profileID { return false }
    guard
      let id = session.addSpace(
        name: name, sharingProfile: profileID, tint: tint, customRGB: customRGB)
    else {
      return false
    }
    if let symbol { _ = session.updateSpaceSymbol(id, symbol: symbol) }
    save()
    return true
  }

  @discardableResult
  func updateSpace(
    _ id: UUID, name: String, tint: SpaceTint, customRGB: SpaceRGBColor? = nil,
    symbol: String? = nil
  ) -> Bool {
    guard session.updateSpace(id, name: name, tint: tint, customRGB: customRGB) else {
      return false
    }
    if let symbol { _ = session.updateSpaceSymbol(id, symbol: symbol) }
    save()
    return true
  }

  @discardableResult
  func removeSpace(_ id: UUID) -> Bool {
    guard session.removeSpace(id, favoriteDisposition: .closePage) else { return false }
    save()
    return true
  }

  func spaceRemovalImpact(_ id: UUID) -> SpaceRemovalImpact {
    onSpaceRemovalImpact?(id)
      ?? {
        guard let space = session.spaces.first(where: { $0.id == id }) else {
          return SpaceRemovalImpact(tabs: 0, windows: 1)
        }
        let lastProfileSpace = session.spaces.filter { $0.profileID == space.profileID }.count == 1
        let favorites =
          lastProfileSpace
          ? session.favoritePages.filter {
            session.profileID(forTabID: $0.tab.id) == space.profileID
          }.count
          : 0
        return SpaceRemovalImpact(tabs: space.tabs.count, windows: 1, favoritePages: favorites)
      }()
  }
}
