// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

/// Where the Settings window is. It outlives the views, so a menu command leads to a page without
/// drawing the window anew: open questions, unsaved names and the place on the page stay.
@MainActor @Observable
final class SettingsNavigationModel {
  /// A row that the search leads to. Going to the same row again is a new destination.
  struct Destination: Equatable {
    let row: SettingsRow
    private let id = UUID()

    init(row: SettingsRow) { self.row = row }
  }

  enum ExtensionScope: Hashable { case allProfiles, oneProfile }

  private(set) var section = BrowserSettingsSection.general
  private(set) var destination: Destination?
  var query = ""
  /// The menu command Clear History opens the privacy page with this question.
  var asksToClearHistory = false
  var extensionScope = ExtensionScope.allProfiles
  /// Counts how often Settings opened. The views stay, so they look again when it changes.
  private(set) var openings = 0

  var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// Ends the search, because its results stand in the place of the pages.
  func show(_ section: BrowserSettingsSection) {
    query = ""
    destination = nil
    self.section = section
  }

  /// Goes to a row and marks it. The search stays, so the next result is one key away.
  func show(_ row: SettingsRow) {
    section = row.section
    destination = Destination(row: row)
  }

  /// The extensions of the profile that the pages show.
  func showExtensionsOfProfile() {
    extensionScope = .oneProfile
    show(.extensions)
  }

  /// Without a section Settings opens where it was left.
  func windowOpens(at section: BrowserSettingsSection?) {
    openings += 1
    if let section { show(section) }
  }

  func windowClosed() {
    query = ""
    destination = nil
    asksToClearHistory = false
  }
}
