// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

struct BugReportArchiveTests {
  @Test func saveWritesReadableZipWithPrivatePermissionsAndOriginalContents() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(
      path: "bug-report-zip-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let contents = [
      "metadata.json": Data(#"{"source":"fixture"}"#.utf8),
      "empty.txt": Data(),
      "screenshot.png": Data((0...255).map(UInt8.init)),
    ]
    let archive = try await BugReportArchive.save(files: contents, directory: directory)
    #expect(try Data(contentsOf: archive).starts(with: [0x50, 0x4b]))
    let attributes = try FileManager.default.attributesOfItem(atPath: archive.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

    let extracted = directory.appending(path: "extracted")
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/unzip")
    process.arguments = ["-q", archive.path, "-d", extracted.path]
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    #expect(
      try Set(FileManager.default.contentsOfDirectory(atPath: extracted.path)) == Set(contents.keys)
    )
    for (name, expected) in contents {
      #expect(try Data(contentsOf: extracted.appending(path: name)) == expected)
    }
  }

  @Test(arguments: [
    "../bad", "sub/file", "sub\\file", "file\0name", ".", "", String(repeating: "x", count: 256),
  ])
  func invalidMemberDoesNotLeaveAnArchive(name: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    await #expect(throws: DeveloperModeFailure.self) {
      try await BugReportArchive.save(files: [name: Data()], directory: directory)
    }
    #expect(!FileManager.default.fileExists(atPath: directory.path))
  }

  @Test func harRedactsURLCredentialsQueryValuesAndFragments() throws {
    let secretURL =
      "https://report-user:fixture-password@report.localhost/data?token=fixture-token&mode=private#fixture-fragment"
    let report = BugReportArchive.har(
      snapshot: [
        "resources": [["url": secretURL, "start": 0.0, "duration": 1.0]],
        "network": [
          [
            "url": secretURL, "start": 0.0, "end": 1.0,
            "error":
              "Failed https://error-user:error-password@report.localhost/data?token=error-token#error-fragment",
          ]
        ],
      ],
      includeSensitiveHeaders: false, version: "test")
    let encoded = try JSONSerialization.data(withJSONObject: report)
    let serialized = String(decoding: encoded, as: UTF8.self)

    #expect(!serialized.contains("fixture-password"))
    #expect(!serialized.contains("fixture-token"))
    #expect(!serialized.contains("fixture-fragment"))
    #expect(!serialized.contains("error-password"))
    #expect(!serialized.contains("error-token"))
    #expect(!serialized.contains("error-fragment"))
    let log = try #require(report["log"] as? [String: Any])
    let entries = try #require(log["entries"] as? [[String: Any]])
    let request = try #require(entries.first?["request"] as? [String: Any])
    let query = try #require(request["queryString"] as? [[String: String]])
    #expect(
      query == [
        ["name": "token", "value": "[redacted]"], ["name": "mode", "value": "[redacted]"],
      ])
  }
}
