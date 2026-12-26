// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct DownloadsModelTests {
  @Test func deletionReleasesOnlyTheRemovedProfileAndCancelsPendingWork() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "report.pdf")
    try Data("report".utf8).write(to: file)
    let removed = UUID()
    let kept = UUID()
    let model = DownloadsModel(profileDirectory: { _ in root })
    #expect(await eventually { model.libraryItems(in: removed).count == 1 })
    #expect(await eventually { model.libraryItems(in: kept).count == 1 })
    weak var source = model.profileFolders[removed]
    #expect(source != nil)
    model.fileActionFailed(profileID: removed)
    let generated = await DownloadsFolderFile.read(file)
    model.registerGeneratedFile(try #require(generated), profileID: removed)
    model.removeProfile(removed)
    #expect(source == nil)
    #expect(model.notices[removed] == nil)
    #expect(Set(model.profileFolders.keys) == [kept])
    #expect(model.libraryItems(in: kept).count == 1)
  }

  @Test func directoryChangeReplacesCachedProfileFolder() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let original = root.appending(path: "original")
    let replacement = root.appending(path: "replacement")
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("old".utf8).write(to: original.appending(path: "old.pdf"))
    try Data("new".utf8).write(to: replacement.appending(path: "new.pdf"))

    let profileID = UUID()
    var directory = original
    let model = DownloadsModel(profileDirectory: { _ in directory })

    #expect(await eventually { model.libraryItems(in: profileID).map(\.filename) == ["old.pdf"] })
    directory = replacement
    #expect(await eventually { model.libraryItems(in: profileID).map(\.filename) == ["new.pdf"] })
  }

  @Test func downloadRecordsRejectBooleansInNumericFields() throws {
    let valid: [String: Any] = [
      "id": "8ce51349-a188-4bad-bd1c-011b48e48ca6",
      "filename": "file.txt",
      "path": "/tmp/file.txt",
      "url": "https://example.test/file",
      "state": "downloading",
      "paused": false,
      "dangerous": false,
      "offTheRecord": false,
      "received": 10.0,
      "total": 20.0,
      "startTime": 1.0,
    ]

    for field in ["received", "total", "startTime"] {
      let record = try json(valid.merging([field: true]) { _, new in new })
      let model = DownloadsModel()
      let profileID = UUID()
      model.changed(record, profileID: profileID)
      #expect(model.items(in: profileID).isEmpty, "Accepted boolean for \(field)")
    }
  }

  @Test func normalizesChromiumMillisecondStartTimesToSeconds() throws {
    let profileID = UUID()
    let model = DownloadsModel()
    let record: [String: Any] = [
      "id": "8ce51349-a188-4bad-bd1c-011b48e48ca6",
      "filename": "archive.zip",
      "path": "/tmp/archive.zip",
      "url": "https://example.test/archive.zip",
      "state": "downloading",
      "paused": false,
      "dangerous": false,
      "offTheRecord": false,
      "received": 10.0,
      "total": 20.0,
      "startTime": 1_764_800_000_000.0,
    ]
    model.changed(record, profileID: profileID)
    let item = try #require(model.items(in: profileID).first)
    #expect(item.startTime == 1_764_800_000.0)
  }

  @Test func readsARecordWithFieldsItDoesNotKnow() throws {
    let profileID = UUID()
    let model = DownloadsModel()
    let record = try json([
      "id": "8ce51349-a188-4bad-bd1c-011b48e48ca6", "filename": "archive.zip",
      "path": "/tmp/archive.zip", "url": "https://example.test/archive.zip",
      "state": "downloading", "paused": false, "dangerous": false, "offTheRecord": false,
      "received": 10.0, "total": 20.0, "startTime": 1.0,
      "tabId": "1f0e7a2c-5d3b-4c55-9a51-0a5f4f1f7a10", "userGesture": true,
    ])
    model.changed(record, profileID: profileID)
    #expect(model.items(in: profileID).map(\.filename) == ["archive.zip"])
  }

  private func json(_ value: [String: Any]) throws -> [String: Any] {
    let data = try JSONSerialization.data(withJSONObject: value)
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }
}
