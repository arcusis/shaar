// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The pages, or what the search found. A system list, so the arrow keys, VoiceOver and Hebrew work
/// as in every other sidebar of macOS.
struct SettingsSidebar: View {
  let navigation: SettingsNavigationModel
  let results: [SettingsSearchRegistry.Entry]

  var body: some View {
    Group {
      if navigation.isSearching { found } else { pages }
    }
    .listStyle(.sidebar)
    .task(id: navigation.query) { await speakResults() }
  }

  private var pages: some View {
    List(
      selection: Binding(
        get: { Optional(navigation.section) },
        set: { if let section = $0 { navigation.show(section) } })
    ) {
      ForEach(BrowserSettingsSection.Group.allCases) { group in
        Section {
          ForEach(group.sections, content: row)
        } header: {
          if let title = group.title { Text(title) }
        }
      }
    }
  }

  private func row(_ section: BrowserSettingsSection) -> some View {
    Label {
      Text(section.title)
    } icon: {
      SettingsSectionBadge(section: section)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(section.title)
    .accessibilityAddTraits(navigation.section == section ? .isSelected : [])
    .accessibilityIdentifier("settings.section.\(section.rawValue)")
    .tag(section)
  }

  @ViewBuilder
  private var found: some View {
    if results.isEmpty {
      ContentUnavailableView.search(text: navigation.query)
    } else {
      List(
        selection: Binding(
          get: { navigation.destination?.row },
          set: { if let row = $0 { navigation.show(row) } })
      ) {
        ForEach(results, content: row)
      }
    }
  }

  private func row(_ entry: SettingsSearchRegistry.Entry) -> some View {
    Label {
      VStack(alignment: .leading, spacing: 1) {
        Text(entry.title).lineLimit(2)
        Text(entry.row.section.title).font(.caption).foregroundStyle(.secondary)
      }
    } icon: {
      SettingsSectionBadge(section: entry.row.section)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("settings.search.\(entry.row.rawValue)")
    .tag(entry.row)
  }

  /// Once the typing rests. VoiceOver would otherwise read a number for every letter.
  private func speakResults() async {
    guard navigation.isSearching else { return }
    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
    AccessibilityNotification.Announcement(
      SettingsL10n.plural("%lld results", count: results.count)
    ).post()
  }
}
