// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct MediaCaptureIndicator: View {
  let store: BrowserStore
  let engine: BrowserEngine

  var body: some View {
    let capturingTabs = self.capturingTabs
    if !capturingTabs.isEmpty {
      Menu {
        ForEach(capturingTabs) { tab in
          Button {
            store.perform(.tab(space: tab.spaceID, tab: tab.id))
          } label: {
            Text("\(tab.spaceName): \(tab.title) — \(tab.resources)")
          }
        }
      } label: {
        Label(PanelsL10n.string("In use"), systemImage: captureSymbol(for: capturingTabs))
          .font(.caption.weight(.semibold)).foregroundStyle(.red)
          .spoken(as: PanelsL10n.plural("%d active capture tabs", count: capturingTabs.count))
      }
      .menuIndicator(.hidden)
      .menuStyle(.borderlessButton)
      .help(
        PanelsL10n.string(
          "Camera, microphone, or screen capture is active. Choose a tab to return to it.")
      )
    }
  }

  private func captureSymbol(for tabs: [CapturingTab]) -> String {
    if tabs.contains(where: { $0.camera }) { return "camera.fill" }
    if tabs.contains(where: { $0.microphone }) { return "mic.fill" }
    return "display"
  }

  private var capturingTabs: [CapturingTab] {
    let mediaAccess = engine.mediaAccess
    var remaining = 0
    for access in mediaAccess.values where access.isCapturing {
      remaining += 1
    }
    guard remaining > 0 else { return [] }

    let session = store.session
    var favorites: [CapturingTab] = []

    if !session.favoritePages.isEmpty {
      var profileIDByFavoriteID: [UUID: UUID]?
      var selectedSpace: BrowserSpace?
      var firstSpaceByProfileID: [UUID: BrowserSpace]?

      for page in session.favoritePages {
        guard let access = mediaAccess[page.tab.id], access.isCapturing else { continue }
        if profileIDByFavoriteID == nil {
          var favoritesMap: [UUID: UUID] = [:]
          favoritesMap.reserveCapacity(session.favorites.count)
          for favorite in session.favorites where favoritesMap[favorite.id] == nil {
            favoritesMap[favorite.id] = favorite.profileID
          }
          profileIDByFavoriteID = favoritesMap

          var spacesMap: [UUID: BrowserSpace] = [:]
          for space in session.spaces {
            if space.id == session.selectedSpaceID, selectedSpace == nil {
              selectedSpace = space
            }
            if spacesMap[space.profileID] == nil {
              spacesMap[space.profileID] = space
            }
          }
          firstSpaceByProfileID = spacesMap
        }
        guard let profileID = profileIDByFavoriteID?[page.favoriteID] else { continue }
        let space: BrowserSpace?
        if let selectedSpace, selectedSpace.profileID == profileID {
          space = selectedSpace
        } else {
          space = firstSpaceByProfileID?[profileID]
        }
        guard let space else { continue }
        favorites.append(
          CapturingTab(
            id: page.tab.id, spaceID: space.id, spaceName: space.name,
            title: page.tab.displayName, resources: resources(for: access), camera: access.camera,
            microphone: access.microphone))
        remaining -= 1
        if remaining == 0 { return favorites }
      }
    }

    var ordinary: [CapturingTab] = []
    for space in session.spaces {
      for tab in space.tabs {
        guard let access = mediaAccess[tab.id], access.isCapturing else { continue }
        ordinary.append(
          CapturingTab(
            id: tab.id, spaceID: space.id, spaceName: space.name,
            title: tab.displayName, resources: resources(for: access), camera: access.camera,
            microphone: access.microphone))
        remaining -= 1
        if remaining == 0 { return ordinary + favorites }
      }
    }
    return ordinary + favorites
  }

  private func resources(for access: MediaAccessState) -> String {
    let resources = [
      access.camera ? PanelsL10n.string("camera") : nil,
      access.microphone ? PanelsL10n.string("microphone") : nil,
      access.screen ? PanelsL10n.string("screen") : nil,
    ].compactMap { $0 }
    let formatter = ListFormatter()
    formatter.locale = PanelsL10n.formattingLocale()
    return formatter.string(from: resources) ?? resources.joined(separator: ", ")
  }
}

private struct CapturingTab: Identifiable {
  let id: UUID
  let spaceID: UUID
  let spaceName: String
  let title: String
  let resources: String
  let camera: Bool
  let microphone: Bool
}
