// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserTestSupport
import Foundation
import Testing

@testable import ArcusisBrowser

@Test func harRedactsSensitiveHeaderNamesInBothDirections() throws {
  let values: [[String: Any]] = [
    ["name": "AUTHORIZATION", "value": "fixture-secret"],
    ["name": "Cookie", "value": "session=fixture-secret"],
    ["name": "Set-Cookie", "value": "session=fixture-secret"],
    ["name": "Proxy-Authorization", "value": "fixture-secret"],
    ["name": "X-Authorization", "value": "fixture-custom-auth"],
    ["name": "X-API-Key", "value": "fixture-api-key-secret"],
    ["name": "X-Private-Key", "value": "fixture-private-key"],
    ["name": "X-Refresh-Token", "value": "fixture-refresh-token"],
    ["name": "X-Session-ID", "value": "fixture-session-id"],
    ["name": "X-CSRF-Token", "value": "fixture-csrf-token"],
    ["name": "X-Fixture", "value": "kept"],
  ]
  let snapshot: [String: Any] = [
    "timeOrigin": 1_700_000_000_000.0,
    "network": [
      [
        "url": "http://report.localhost/data", "method": "POST", "start": 1.0,
        "end": 3.0, "status": 200, "headers": values, "responseHeaders": values,
      ]
    ],
    "resources": [["url": "http://report.localhost/data", "start": 1.0, "duration": 2.0]],
  ]
  let redacted = try JSONSerialization.data(
    withJSONObject: BugReportArchive.har(
      snapshot: snapshot, includeSensitiveHeaders: false, version: "test"))
  let included = try JSONSerialization.data(
    withJSONObject: BugReportArchive.har(
      snapshot: snapshot, includeSensitiveHeaders: true, version: "test"))
  #expect(!String(decoding: redacted, as: UTF8.self).contains("fixture-secret"))
  #expect(!String(decoding: redacted, as: UTF8.self).contains("fixture-custom-auth"))
  #expect(!String(decoding: redacted, as: UTF8.self).contains("fixture-api-key-secret"))
  #expect(!String(decoding: redacted, as: UTF8.self).contains("fixture-private-key"))
  #expect(!String(decoding: redacted, as: UTF8.self).contains("fixture-refresh-token"))
  #expect(!String(decoding: redacted, as: UTF8.self).contains("fixture-session-id"))
  #expect(!String(decoding: redacted, as: UTF8.self).contains("fixture-csrf-token"))
  #expect(String(decoding: redacted, as: UTF8.self).contains("kept"))
  #expect(String(decoding: included, as: UTF8.self).contains("fixture-secret"))
  #expect(String(decoding: included, as: UTF8.self).contains("fixture-api-key-secret"))
}

@MainActor @Test func generatedReportSurvivesHistoryRefreshAndStaysProfileScoped() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appending(path: "report.zip")
  try Data("report".utf8).write(to: file)
  let profile = UUID()
  let model = DownloadsModel()
  let generated = await DownloadsFolderFile.read(file)
  model.registerGeneratedFile(try #require(generated), profileID: profile)
  model.restore([], profileID: profile)
  #expect(model.libraryItems(in: profile).first?.filename == "report.zip")
  #expect(model.libraryItems(in: UUID()).isEmpty)
  try FileManager.default.removeItem(at: file)
  model.refreshFiles(in: profile)
  #expect(await eventually { model.libraryItems(in: profile).isEmpty })
}

@Test func reportCreatesSingleZipWithRestrictedPermissions() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = try await BugReportArchive.save(
    files: ["metadata.json": Data("{}".utf8), "network.har": Data("{}".utf8)], directory: root)
  #expect(file.pathExtension == "zip")
  #expect(try Data(contentsOf: file).starts(with: [0x50, 0x4b]))
  #expect(
    try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
  #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
}

@Test func harRejectsNonFiniteTimestampsAndBoundsPageSuppliedStatus() throws {
  let snapshot: [String: Any] = [
    "timeOrigin": Double.infinity,
    "resources": [
      [
        "url": "http://report.localhost/data", "status": Double.greatestFiniteMagnitude,
        "start": Double.infinity,
      ]
    ],
  ]
  let har = BugReportArchive.har(
    snapshot: snapshot, includeSensitiveHeaders: false, version: "test")
  #expect(throws: Never.self) { _ = try JSONSerialization.data(withJSONObject: har) }
}

@Test func harDoesNotAttachLaterRequestHeadersToEarlierResourcesOrInventTimingPhases() throws {
  let url = "https://report.localhost/data"
  let snapshot: [String: Any] = [
    "timeOrigin": 1_700_000_000_000.0,
    "resources": [["url": url, "start": 0.0, "duration": 10.0, "initiator": "navigation"]],
    "network": [
      [
        "url": url, "start": 1000.0, "end": 1100.0, "method": "POST",
        "headers": [["name": "Authorization", "value": "fixture"]],
      ]
    ],
  ]
  let report = BugReportArchive.har(
    snapshot: snapshot, includeSensitiveHeaders: false, version: "test")
  let log = try #require(report["log"] as? [String: Any])
  let entries = try #require(log["entries"] as? [[String: Any]])
  #expect(entries.count == 2)
  #expect((entries[0]["request"] as? [String: Any])?["method"] as? String == "UNKNOWN")
  #expect(
    ((entries[0]["request"] as? [String: Any])?["headers"] as? [[String: String]])?.isEmpty == true)
  #expect((entries[1]["request"] as? [String: Any])?["method"] as? String == "POST")
  #expect((entries[0]["timings"] as? [String: Int])?["wait"] == -1)
  #expect(entries[1]["_timingSource"] as? String == "instrumented-call")
}
