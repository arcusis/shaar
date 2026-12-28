// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Every menu shortcut, grouped by menu, read from the same menu definitions the app installs.
struct SettingsShortcutsPane: View {
  @State private var search = ""
  @State private var topic: ShortcutTopic?
  @State private var catalog = ShortcutCatalog.installed()

  private var entries: [ShortcutCatalog.Entry] {
    catalog.matching(search).filter { topic == nil || $0.topic == topic }
  }

  private var menus: [String] {
    var seen = Set<String>()
    return entries.map(\.menu).filter { seen.insert($0).inserted }
  }

  var body: some View {
    let entries = entries
    SettingsPage(section: .shortcuts) {
      SettingsFilterField(prompt: SettingsL10n.string("Search shortcuts"), text: $search)
        .settingsRow(.keyboardShortcuts)
      topicFilter
    } content: {
      ForEach(menus, id: \.self) { menu in
        Section(menu) {
          ForEach(entries.filter { $0.menu == menu }, content: row)
        }
      }
      if entries.isEmpty {
        Section {
          Text(
            search.isEmpty
              ? SettingsL10n.string("No shortcuts")
              : SettingsL10n.format("No shortcuts match \"%@\".", .string(search))
          )
          .foregroundStyle(.secondary)
        }
      }
    }
  }

  // Equal-width segments can make the whole form wider than the detail column.
  private var topicFilter: some View {
    let name = SettingsL10n.string("Show")
    let choices = [nil] + ShortcutTopic.allCases
    let title = { (topic: ShortcutTopic?) in topic?.title ?? SettingsL10n.string("All") }
    let segments = SettingsSegments(
      name: name, choices: choices, selection: $topic, title: title
    ).fixedSize()

    return ViewThatFits(in: .horizontal) {
      segments
      segments.controlSize(.small)
      Picker(name, selection: $topic) {
        ForEach(choices, id: \.self) { choice in
          Text(title(choice)).tag(choice)
        }
      }
      .pickerStyle(.menu)
      .labelsHidden()
    }
    .accessibilityIdentifier("settings.shortcuts.topic")
  }

  private func row(_ entry: ShortcutCatalog.Entry) -> some View {
    LabeledContent(entry.localizedTitle) {
      if entry.keycaps.isEmpty {
        Text(entry.displayKeys)
          .foregroundStyle(.tertiary)
          .accessibilityLabel(SettingsL10n.string("No shortcut"))
      } else {
        SettingsKeycaps(keys: entry.keycaps, spokenKeys: entry.spokenKeys)
      }
    }
  }
}

/// What a shortcut is for. The menus of macOS sort by place, not by purpose.
enum ShortcutTopic: CaseIterable, Identifiable {
  case navigation, tabsAndSpaces, page, developer

  var id: Self { self }

  var title: String {
    switch self {
    case .navigation: SettingsL10n.string("Navigation")
    case .tabsAndSpaces: SettingsL10n.string("Tabs & Spaces")
    case .page: SettingsL10n.string("Page")
    case .developer: SettingsL10n.string("Developer")
    }
  }

  /// Nil for commands of the app itself. A new command has to be sorted in here.
  init?(_ command: BrowserMenuCommand) {
    switch command {
    case .search, .back, .forward, .reload, .hardReload, .stopLoading, .openFile, .pasteAndGo,
      .history, .clearHistory, .recentlyClosed, .bookmarkPage, .bookmarks, .exportBookmarks,
      .importFromBrowser, .downloads:
      self = .navigation
    case .newTab, .closeTab, .reopenClosed, .splitView, .addFavorite, .createFolder, .sidebar,
      .newSpace, .editSpace, .nextSpace, .previousSpace, .newWindow, .newPrivateWindow,
      .newMiniWindow, .closeWindow, .reopenClosedWindow, .restorePreviousSession, .nextWindow,
      .previousWindow:
      self = .tabsAndSpaces
    case .find, .findNext, .findPrevious, .zoomIn, .zoomOut, .actualSize, .print, .savePage,
      .sharePage, .fullScreen:
      self = .page
    case .developerTools, .chromiumDeveloperTools, .inspector, .inspectorCopy, .inspectorSource,
      .inspectorAgentCopy:
      self = .developer
    case .extensions, .help, .minimizeWindow, .zoomWindow, .bringAllToFront, .settings, .quit,
      .checkForUpdates:
      return nil
    }
  }
}

extension ShortcutCatalog.Entry {
  /// Nil also for the standard items of macOS, such as Copy.
  var topic: ShortcutTopic? {
    command.flatMap(BrowserMenuCommand.init(rawValue:)).flatMap(ShortcutTopic.init)
  }
}
