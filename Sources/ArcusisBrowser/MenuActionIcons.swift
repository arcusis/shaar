// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// Single source of truth for SF Symbols used beside menu actions across the app.
enum MenuActionIcon: String, CaseIterable, Sendable {
  case changeIcon
  case rename
  case edit
  case themeColor
  case profile
  case newProfile
  case newFolder
  case folder
  case newSpace
  case spaces
  case moveToSpace
  case moveToFolder
  case moveLeft
  case moveRight
  case moveUp
  case moveDown
  case moveOut
  case delete
  case quickLook
  case showInFinder
  case open
  case openInNewTab
  case pause
  case resume
  case cancel
  case removeFromList
  case reload
  case duplicate
  case copyURL
  case share
  case pasteAndGo
  case splitView
  case newTabRight
  case newTabBelow
  case separateFromSplit
  case addToFavorites
  case removeFavorite
  case resetAddress
  case pin
  case unpin
  case keepAlive
  case stopKeepAlive
  case agentAllow
  case agentStop
  case closeTab
  case closeOtherTabs
  case reopenTab
  case recentlyClosed
  case downloads
  case bookmarks
  case addBookmark
  case history
  case select
  case deselect
  case filter
  case importData

  var symbol: String {
    switch self {
    case .changeIcon: "face.smiling"
    case .rename, .edit: "pencil"
    case .themeColor: "paintpalette"
    case .profile: "person.crop.circle"
    case .newProfile: "person.badge.plus"
    case .newFolder: "folder.badge.plus"
    case .folder, .moveToFolder, .showInFinder: "folder"
    case .newSpace: "rectangle.stack.badge.plus"
    case .spaces, .moveToSpace: "square.grid.2x2"
    case .moveLeft: "arrow.left"
    case .moveRight: "arrow.right"
    case .moveUp: "arrow.up"
    case .moveDown: "arrow.down"
    case .moveOut: "arrow.uturn.left"
    case .delete: "trash"
    case .quickLook: "eye"
    case .open: "arrow.up.forward.square"
    case .openInNewTab: "plus.rectangle.on.rectangle"
    case .pause: "pause.fill"
    case .resume: "play.fill"
    case .cancel, .closeTab: "xmark"
    case .removeFromList: "minus.circle"
    case .reload: "arrow.clockwise"
    case .duplicate: "plus.square.on.square"
    case .copyURL: "link"
    case .share: "square.and.arrow.up"
    case .pasteAndGo: "doc.on.clipboard"
    case .splitView, .newTabRight: "rectangle.split.2x1"
    case .newTabBelow: "rectangle.split.1x2"
    case .separateFromSplit: "arrow.up.left.and.arrow.down.right"
    case .addToFavorites: "star"
    case .removeFavorite: "star.slash"
    case .resetAddress: "arrow.counterclockwise"
    case .pin: "pin"
    case .unpin: "pin.slash"
    case .keepAlive: "bolt"
    case .stopKeepAlive: "bolt.slash"
    case .agentAllow: AgentTabSign.symbol
    case .agentStop: "hand.raised"
    case .closeOtherTabs: "xmark.square"
    case .reopenTab: "arrow.uturn.backward"
    case .recentlyClosed: "clock.arrow.circlepath"
    case .downloads: "arrow.down.circle"
    case .bookmarks, .addBookmark: "bookmark"
    case .history: "clock"
    case .select: "checkmark.circle"
    case .deselect: "circle"
    case .filter: "line.3.horizontal.decrease.circle"
    case .importData: "square.and.arrow.down"
    }
  }

  static func downloadAction(_ action: DownloadAction) -> MenuActionIcon {
    switch action {
    case .pause: .pause
    case .resume: .resume
    case .cancel: .cancel
    case .remove: .removeFromList
    }
  }
}

struct MenuActionLabel: View {
  let title: String
  let symbol: String

  var body: some View {
    Label {
      Text(title)
    } icon: {
      Image(systemName: symbol)
        .accessibilityHidden(true)
    }
    .labelStyle(.titleAndIcon)
    .accessibilityLabel(title)
  }
}

struct SpaceMenuLabel: View {
  let name: String
  let symbol: String

  var body: some View {
    Label {
      Text(name)
    } icon: {
      SymbolImage.forMenu(symbol)
        .accessibilityHidden(true)
    }
    .labelStyle(.titleAndIcon)
    .accessibilityLabel(name)
  }
}

extension Button where Label == MenuActionLabel {
  init(
    _ title: String, icon: MenuActionIcon, role: ButtonRole? = nil,
    action: @escaping () -> Void
  ) {
    self.init(role: role, action: action) {
      MenuActionLabel(title: title, symbol: icon.symbol)
    }
  }
}

struct MenuActionButton: View {
  let title: String
  let icon: MenuActionIcon
  let showIcon: Bool
  var role: ButtonRole?
  let action: () -> Void

  init(
    _ title: String, icon: MenuActionIcon, showIcon: Bool, role: ButtonRole? = nil,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.icon = icon
    self.showIcon = showIcon
    self.role = role
    self.action = action
  }

  var body: some View {
    if showIcon {
      Button(title, icon: icon, role: role, action: action)
    } else {
      Button(title, role: role, action: action)
    }
  }
}

extension Menu where Label == MenuActionLabel {
  init(_ title: String, icon: MenuActionIcon, @ViewBuilder content: () -> Content) {
    self.init(content: content) {
      MenuActionLabel(title: title, symbol: icon.symbol)
    }
  }
}
