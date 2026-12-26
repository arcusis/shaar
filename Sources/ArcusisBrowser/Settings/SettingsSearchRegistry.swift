// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// Every place on the pages that the search can lead to.
enum SettingsRow: String, CaseIterable, Identifiable {
  case defaultBrowser, startup, externalLinks, quitWarning, searchEngine, sleepingTabs
  case neverSleepingSites, miniWindowSites, importData, language
  case theme, sidebar
  case profileIdentity, downloadFolder, spaces, accounts, profileExtensions, profileDeletion
  case installedExtensions
  case historyKeepTime, autofill, privateWindows, macPermissions
  case clearHistory, secureConnections, websiteData, thirdPartyCookies, sitePermissions
  case protectedVideo
  case keyboardShortcuts
  case developmentMode, sourceEditor, projectFolders, simulations, unpackedExtensions
  #if !SHAAR_APPSTORE
    case softwareUpdates
    case agentAccess, agentPrograms, agentCommand
  #endif
  case version, diagnostics

  var id: Self { self }

  var section: BrowserSettingsSection {
    switch self {
    case .defaultBrowser, .startup, .externalLinks, .quitWarning, .searchEngine, .sleepingTabs,
      .neverSleepingSites, .miniWindowSites, .importData, .language:
      .general
    case .theme, .sidebar: .appearance
    case .profileIdentity, .downloadFolder, .spaces, .accounts, .profileExtensions,
      .profileDeletion:
      .profiles
    case .installedExtensions: .extensions
    case .historyKeepTime, .autofill, .privateWindows, .macPermissions, .clearHistory,
      .secureConnections, .websiteData, .thirdPartyCookies, .sitePermissions, .protectedVideo:
      .privacy
    case .keyboardShortcuts: .shortcuts
    case .developmentMode, .sourceEditor, .projectFolders, .simulations, .unpackedExtensions:
      .developer
    #if !SHAAR_APPSTORE
      case .softwareUpdates: .general
      case .agentAccess, .agentPrograms, .agentCommand: .aiAgents
    #endif
    case .version, .diagnostics: .about
    }
  }

  /// The name of the row and other words for it, both as keys of the catalog.
  var searchTexts: (title: String, words: String) {
    switch self {
    case .defaultBrowser: ("Default browser", "make default, http, https, links")
    case .startup: ("On startup", "launch, open, restore, windows, tabs, session")
    case .externalLinks: ("Links from other apps open in", "mini window, main window, external")
    case .quitWarning: ("Warn before quitting with Command-Q", "quit, close, confirm")
    case .searchEngine:
      ("Search engine", "Google, DuckDuckGo, Bing, Brave, Kagi, Ecosia, Perplexity, address bar")
    case .sleepingTabs: ("Sleep inactive tabs", "memory, sleeping, discard, suspend, battery")
    case .neverSleepingSites: ("Sites that never sleep", "keep awake, exceptions, sleeping tabs")
    case .miniWindowSites: ("Sites with a fixed Space", "mini window, route, links, Space")
    case .importData:
      (
        "Import from another browser",
        "bookmarks, history, Chrome, Safari, Arc, Firefox, Edge, Brave, move"
      )
    case .language: ("Language", "English, Hebrew, translation, right to left")
    case .theme: ("Theme", "dark mode, light mode, night, colors, appearance")
    case .sidebar: ("Show sidebar in new windows", "hide, tabs, left, right, panel")
    case .profileIdentity: ("Profile name, icon and color", "rename, badge, picture, person")
    case .downloadFolder: ("Download folder", "downloads, files, save, location")
    case .spaces: ("Spaces using this profile", "Space, workspace, tabs")
    case .accounts:
      ("Accounts", "sign in, log in, Google, Gmail, Microsoft, Outlook, Apple, iCloud")
    case .profileExtensions: ("Extensions of this profile", "add-ons, plugins, Bitwarden")
    case .profileDeletion: ("Delete Profile…", "remove, erase")
    case .installedExtensions:
      (
        "Extensions",
        "add-ons, plugins, Chrome Web Store, Bitwarden, ad blocker, passwords, toolbar"
      )
    case .historyKeepTime: ("Keep history for", "browsing history, delete, visited pages, days")
    case .autofill:
      ("Offer to save cards and addresses", "autofill, credit card, forms, passwords, Bitwarden")
    case .privateWindows:
      ("Private Windows", "incognito, trackers, cookies, WebRTC, referrer, private browsing")
    case .macPermissions:
      ("macOS Permissions", "camera, microphone, location, notifications, screen recording")
    case .clearHistory: ("Clear History", "delete, browsing history, closed tabs, erase")
    case .secureConnections: ("Always use secure connections", "HTTPS, TLS, encryption, security")
    case .websiteData:
      ("Website Data", "clear cookies, cache, cached files, site data, storage, sign out")
    case .thirdPartyCookies: ("Block Third-Party Cookies", "tracking, cookie, privacy")
    case .sitePermissions:
      ("Site Permissions", "camera, microphone, location, notifications, pop-ups, reset")
    case .protectedVideo:
      ("Protected video", "Netflix, Disney, streaming, DRM, WebKit, Safari, web engine")
    case .keyboardShortcuts: ("Shortcuts", "keyboard, keys, hotkeys, commands")
    case .developmentMode:
      (
        "Automatically turn on Dev Mode for local development pages",
        "localhost, 127.0.0.1, port, developer, local, server"
      )
    case .sourceEditor:
      ("Source editor", "VS Code, vscode, Cursor, Zed, JetBrains, IDE, open source")
    case .projectFolders: ("Trusted project folders", "workspace, source, path, code, repository")
    case .simulations: ("Simulations", "device, phone, slow network, offline, location, time zone")
    case .unpackedExtensions:
      ("Unpacked extensions", "developer mode, load unpacked, Manifest V3, extension")
    #if !SHAAR_APPSTORE
      case .softwareUpdates: ("Software updates", "new version, upgrade, automatic")
      case .agentAccess:
        ("Let AI agents use Shaar", "MCP, automation, assistant, control, pointer")
      case .agentPrograms: ("AI programs", "Claude, Codex, Cursor, Gemini, connect, MCP")
      case .agentCommand: ("Terminal command and manual setup", "shaar, CLI, shell, MCP, PATH")
    #endif
    case .version: ("Version", "about, build, release")
    case .diagnostics: ("Copy Diagnostics", "support, bug, problem, engine, macOS")
    }
  }
}

/// Finds rows by their name, by other words for them and by the name of their page. In Hebrew the
/// English words count too, because many people know settings by those.
struct SettingsSearchRegistry {
  struct Entry: Identifiable, Equatable {
    let row: SettingsRow
    let title: String
    /// What the search reads, the most important first.
    fileprivate let fields: [String]

    var id: SettingsRow { row }

    /// How well the entry fits, 0 is best. Nil if a word is missing.
    fileprivate func distance(to words: [Substring]) -> Int? {
      var total = 0
      for word in words {
        guard let place = fields.firstIndex(where: { $0.localizedStandardContains(word) })
        else { return nil }
        total += place
      }
      return total
    }
  }

  let entries: [Entry]

  /// Without the rows that this copy of Shaar, its engine or its data does not have.
  init(without missing: Set<SettingsRow>, language: BrowserLanguage = .currentLaunchLanguage) {
    func text(_ key: String) -> String {
      BrowserLocalization.string(key, table: "Settings", language: language)
    }
    entries = SettingsRow.allCases.filter { !missing.contains($0) }.map { row in
      let (title, words) = row.searchTexts
      return Entry(
        row: row, title: text(title),
        fields: [
          text(title), text(words), title, words, row.section.title(language: language),
        ])
    }
  }

  func results(for query: String) -> [Entry] {
    let words = query.split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return [] }
    return entries.enumerated()
      .compactMap { index, entry in
        entry.distance(to: words).map { (entry: entry, distance: $0, index: index) }
      }
      .sorted { ($0.distance, $0.index) < ($1.distance, $1.index) }
      .map(\.entry)
  }
}
