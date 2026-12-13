// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite("Session recovery banner")
struct SessionRecoveryBannerTests {
  @Test func messageUsesTheLaunchLanguagePluralForm() {
    let expected = BrowserLocalization.plural(
      "Previous session available (%d tabs)", count: 1, table: "Shell",
      language: BrowserLanguage.currentLaunchLanguage)

    #expect(SessionRecoveryBanner.message(tabCount: 1) == expected)
    #expect(
      SessionRecoveryBanner.message(tabCount: 1) != SessionRecoveryBanner.message(tabCount: 3))
  }

  @Test func actionsAreLocalizedThroughTheShellCatalog() {
    for key in ["Restore Session", "Dismiss", "Restore Previous Session"] {
      let hebrew = BrowserLocalization.string(key, table: "Shell", language: .hebrew)
      #expect(hebrew != key)
    }
  }
}

@MainActor
@Suite("Session marker")
struct SessionMarkerTests {
  private func makeFile() throws -> (URL, WorkspaceFile) {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "shaar-session-marker-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = WorkspaceFile(
      url: dir.appending(path: "workspace.json"),
      legacySessionURL: dir.appending(path: "session.json"))
    return (dir, file)
  }

  @Test func storeMarksTheSessionActiveWhenItCanSave() throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }

    _ = try BrowserWorkspaceStore(file: file)

    #expect(FileManager.default.fileExists(atPath: file.sessionActiveMarkerURL.path))
  }

  @Test func storeThatCannotSaveLeavesTheMarkerAlone() throws {
    let (dir, file) = try makeFile()
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data("not json".utf8).write(to: file.url)

    let store = try BrowserWorkspaceStore(file: file)

    #expect(store.storageNotice != nil)
    #expect(!FileManager.default.fileExists(atPath: file.sessionActiveMarkerURL.path))
  }
}
