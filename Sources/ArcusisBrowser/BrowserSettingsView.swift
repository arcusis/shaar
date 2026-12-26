// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

enum BrowserSettingsAccessibility {
  static func profileSelectionTraits(isSelected: Bool) -> AccessibilityTraits {
    isSelected ? .isSelected : []
  }

  static func openSpaceLabel(
    name: String, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Open %@", table: "Settings", language: language, arguments: [.string(name)])
  }

  static func disconnectAccountLabel(
    account: ConnectedAccount, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Disconnect %@ from %@", table: "Settings", language: language,
      arguments: [.string(account.email), .string(account.provider.title)])
  }

  static func openPermissionSettingsLabel(
    name: String, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Open %@ Settings", table: "Settings", language: language, arguments: [.string(name)])
  }

  static func resetPermissionsLabel(
    origin: String, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Reset permissions for %@", table: "Settings", language: language,
      arguments: [.string(origin)])
  }
}

struct BrowserSettingsProfile: Identifiable {
  let id: UUID
  let name: String
  let color: ProfileColorChoice
  let symbol: String
  let spaces: [BrowserSettingsSpace]
  let accounts: [ConnectedAccount]
  let downloadDirectory: URL?
  let defaultDownloadDirectory: URL?
  let canChooseDownloadDirectory: Bool
  var spaceCount: Int { spaces.count }
  var spaceNames: [String] { spaces.map(\.name) }

  init(
    id: UUID, name: String, color: ProfileColorChoice = .none,
    symbol: String = BrowserProfile.defaultSymbol, spaces: [BrowserSettingsSpace],
    accounts: [ConnectedAccount] = [], downloadDirectory: URL? = nil,
    defaultDownloadDirectory: URL? = nil, canChooseDownloadDirectory: Bool = false
  ) {
    self.id = id
    self.name = name
    self.color = color
    self.symbol = symbol
    self.spaces = spaces
    self.accounts = accounts
    self.downloadDirectory = downloadDirectory
    self.defaultDownloadDirectory = defaultDownloadDirectory
    self.canChooseDownloadDirectory = canChooseDownloadDirectory
  }
}

struct BrowserSettingsSpace: Identifiable {
  let id: UUID
  let name: String
  let symbol: String
}

/// A website whose links always open in one Space. The Space may be gone by now.
struct MiniWindowSite: Identifiable, Equatable {
  let host: String
  let spaceName: String?
  var id: String { host }
}

/// The content of the Settings window. Each page is a view of its own in the folder Settings.
struct BrowserSettingsView: View {
  let state: BrowserSettingsState

  var body: some View { SettingsWindowShell(state: state) }
}

enum ProfileNameEditPolicy {
  static func canSave(_ edit: String?) -> Bool {
    edit?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
  }
}
