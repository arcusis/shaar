// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct DownloadsPanelTests {
  @Test func fileActionsFollowDownloadStateAndFileAvailability() throws {
    let store = BrowserStore()
    let profile = store.session.selectedSpace.profileID
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    store.preferences.setDownloadDirectory(root, for: profile)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: ARCShaarRuntime()),
      windowID: "downloads-panel-actions", store: store)
    let file = root.appending(path: "report.pdf")
    try Data("%PDF-1.4".utf8).write(to: file)
    var record: [String: Any] = [
      "id": UUID().uuidString.lowercased(), "filename": file.lastPathComponent,
      "path": file.path, "url": "https://example.test/report.pdf", "state": "downloading",
      "paused": false, "dangerous": false, "offTheRecord": false,
      "received": 50.0, "total": 100.0, "startTime": 1.0,
    ]
    engine.downloads.changed(record, profileID: profile)
    let page = UnseenPage(
      DownloadsPanel(store: store, engine: engine, profileID: profile),
      size: NSSize(width: 560, height: 440))
    defer { page.close() }
    let preview = PanelsL10n.format("Quick Look %@", .string(file.lastPathComponent))
    let open = PanelsL10n.format("Open %@", .string(file.lastPathComponent))
    let reveal = PanelsL10n.format("Show %@ in Finder", .string(file.lastPathComponent))
    #expect(page.button(preview) == nil)
    #expect(page.button(open) == nil)
    #expect(page.button(reveal) == nil)

    record["state"] = "finished"
    engine.downloads.changed(record, profileID: profile)
    page.settle()
    #expect(page.button(preview)?.isEnabled == true)
    #expect(page.button(open)?.isEnabled == true)
    #expect(page.button(reveal)?.isEnabled == true)

    record["dangerous"] = true
    engine.downloads.changed(record, profileID: profile)
    page.settle()
    #expect(page.button(preview) == nil)
    #expect(page.button(open) == nil)
    #expect(page.button(reveal) == nil)

    try FileManager.default.removeItem(at: file)
    record["dangerous"] = false
    engine.downloads.changed(record, profileID: profile)
    page.settle()
    #expect(page.button(preview)?.isEnabled == false)
  }

  @Test func emptyProfileShowsDownloadsEmptyState() async throws {
    let store = BrowserStore()
    let profile = try #require(store.session.profiles.first)
    let profileID = profile.id
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: ARCShaarRuntime()),
      windowID: "downloads-panel-test", store: store)
    let imageURL = FileManager.default.temporaryDirectory.appending(
      path: "downloads-panel-empty-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: imageURL) }

    _ = try VisualCapture.renderOffscreen(
      DownloadsPanel(store: store, engine: engine, profileID: profileID),
      size: NSSize(width: 560, height: 440), appearance: .aqua, to: imageURL)
    let lines = try await VisualTextRecognition.lines(in: imageURL).map { $0.lowercased() }

    #expect(lines.contains("\(profile.name) profile".lowercased()))
    #expect(lines.contains { $0.contains("no downloads") })
    #expect(lines.contains { $0.contains("downloads for this profile appear here") })
  }
}
