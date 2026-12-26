// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite struct SettingsSearchRegistryTests {
  private func rows(
    _ query: String, _ language: BrowserLanguage = .english, without missing: Set<SettingsRow> = []
  ) -> [SettingsRow] {
    SettingsSearchRegistry(without: missing, language: language).results(for: query).map(\.row)
  }

  @Test(arguments: [
    ("dark mode", SettingsRow.theme), ("cookies", .thirdPartyCookies),
    ("localhost", .developmentMode),
    ("vscode", .sourceEditor), ("cursor", .sourceEditor), ("bitwarden", .profileExtensions),
    ("sleep", .sleepingTabs), ("import", .importData), ("history", .historyKeepTime),
    ("https", .defaultBrowser), ("HTTPS encryption", .secureConnections),
    ("camera", .macPermissions), ("netflix", .protectedVideo),
  ])
  func otherWordsLeadToTheRow(query: String, best: SettingsRow) {
    #expect(rows(query).first == best, "\(rows(query))")
  }

  @Test(arguments: [
    ("מצב כהה", SettingsRow.theme), ("עוגיות", .privateWindows), ("dark mode", .theme),
    ("הורדות", .downloadFolder), ("localhost", .developmentMode), ("כרום", .importData),
  ])
  func hebrewFindsHebrewAndEnglishWords(query: String, best: SettingsRow) {
    #expect(rows(query, .hebrew).first == best, "\(rows(query, .hebrew))")
  }

  @Test func theNameOfARowCountsMoreThanOtherWords() throws {
    let found = rows("extensions")
    let page = try #require(found.firstIndex(of: .installedExtensions))
    let unpacked = try #require(found.firstIndex(of: .unpackedExtensions))
    #expect(page < 3 && unpacked < 3 && !found.contains(.protectedVideo))
  }

  @Test func everyWordHasToFit() {
    #expect(rows("clear history") == [.clearHistory])
    #expect(rows("clear zebra").isEmpty)
    #expect(rows("  ").isEmpty)
  }

  @Test func aPageNameFindsAllItsRows() {
    let found = Set(rows("developer & localhost"))
    #expect(found.isSuperset(of: SettingsRow.allCases.filter { $0.section == .developer }))
  }

  @Test func rowsThatThisCopyDoesNotHaveAreNeverFound() {
    let all = SettingsRow.allCases
    for row in all {
      let title = BrowserLocalization.string(
        row.searchTexts.title, table: "Settings", language: .english)
      #expect(rows(title).contains(row), "\(row)")
      #expect(!rows(title, without: [row]).contains(row), "\(row)")
    }
    #expect(SettingsSearchRegistry(without: Set(all)).entries.isEmpty)
  }

  @Test func everyRowAndPageSpeaksHebrew() {
    func hebrew(_ key: String) -> String {
      BrowserLocalization.string(key, table: "Settings", language: .hebrew)
    }
    for row in SettingsRow.allCases {
      #expect(hebrew(row.searchTexts.title) != row.searchTexts.title, "\(row)")
      #expect(hebrew(row.searchTexts.words) != row.searchTexts.words, "\(row)")
    }
    for section in BrowserSettingsSection.allCases {
      #expect(section.title(language: .hebrew) != section.title(language: .english), "\(section)")
    }
  }

  /// A result without its row on a page would lead nowhere.
  @Test func everyRowIsOnAPage() throws {
    let sources = URL(filePath: "Sources/ArcusisBrowser", directoryHint: .isDirectory)
    let files = try #require(
      FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var marked: Set<String> = []
    for case let file as URL in files where file.pathExtension == "swift" {
      let text = try String(contentsOf: file, encoding: .utf8)
      for match in text.matches(of: /\.settingsRow\(\.(\w+)\)/) { marked.insert(String(match.1)) }
    }
    #if SHAAR_APPSTORE
      marked.subtract(["softwareUpdates", "agentAccess", "agentPrograms", "agentCommand"])
    #endif
    #expect(marked == Set(SettingsRow.allCases.map(\.rawValue)))
  }

  @Test func theAppStoreEditionHasNoUpdatesAndNoAgents() {
    let withheld = ["softwareUpdates", "agentAccess", "agentPrograms", "agentCommand"]
    let known = Set(SettingsRow.allCases.map(\.rawValue))
    let current = DistributionChannel.current
    #expect(known.contains(withheld[0]) == current.includesUpdater)
    #expect(withheld.dropFirst().allSatisfy { known.contains($0) == current.includesAIControl })
    #expect(
      BrowserSettingsSection.allCases.contains { $0.rawValue == "aiAgents" }
        == current.includesAIControl)
    #expect(rows("mcp").isEmpty != current.includesAIControl)
  }
}
