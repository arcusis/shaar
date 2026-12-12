// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridgeVerification
import Foundation
import Testing

struct FedCmLocalStateTests {
  private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "shaar-fedcm-prefs-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  @Test func blocksWebIdApiAcrossDefaultAndNamedProfilesWhilePreservingExistingPrefs() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }

    let defaultDir = root.appending(path: "Default", directoryHint: .isDirectory)
    let namedDir = root.appending(path: "Profile work-1", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: namedDir, withIntermediateDirectories: true)

    let defaultPrefsURL = defaultDir.appending(path: "Preferences")
    let namedPrefsURL = namedDir.appending(path: "Preferences")
    let existing: [String: Any] = [
      "profile": [
        "default_content_setting_values": ["notifications": 2],
        "name": "Personal",
      ],
      "keep": true,
    ]
    try JSONSerialization.data(withJSONObject: existing).write(to: defaultPrefsURL)
    try JSONSerialization.data(withJSONObject: ["keep": "named"]).write(to: namedPrefsURL)

    #expect(ARCDisableFedCm(root))

    let defaultState = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: defaultPrefsURL)) as? [String: Any])
    let defaultProfile = try #require(defaultState["profile"] as? [String: Any])
    let defaultSettings = try #require(
      defaultProfile["default_content_setting_values"] as? [String: Any])
    #expect(defaultSettings["webid-api"] as? Int == 2)
    #expect(defaultSettings["notifications"] as? Int == 2)
    #expect(defaultProfile["name"] as? String == "Personal")
    #expect(defaultState["keep"] as? Bool == true)

    let namedState = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: namedPrefsURL)) as? [String: Any])
    let namedProfile = try #require(namedState["profile"] as? [String: Any])
    let namedSettings = try #require(
      namedProfile["default_content_setting_values"] as? [String: Any])
    #expect(namedSettings["webid-api"] as? Int == 2)
    #expect(namedState["keep"] as? String == "named")

    let settled = try Data(contentsOf: defaultPrefsURL)
    #expect(ARCDisableFedCm(root))
    #expect(try Data(contentsOf: defaultPrefsURL) == settled)
  }

  @Test func leavesPreferencesUntouchedWhenProfileEntryIsNotAnObject() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaultDir = root.appending(path: "Default", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
    let prefsURL = defaultDir.appending(path: "Preferences")
    let original = Data(#"{"profile": "invalid"}"#.utf8)
    try original.write(to: prefsURL)

    #expect(!ARCDisableFedCm(root))
    #expect(try Data(contentsOf: prefsURL) == original)
  }

  @Test func blocksWebIdApiInNewlyCreatedProfileDirectoryMidSession() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let newProfile = root.appending(path: "Profile new-session-1", directoryHint: .isDirectory)

    #expect(ARCDisableFedCmInProfileDirectory(newProfile))

    let prefsURL = newProfile.appending(path: "Preferences")
    let state = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: prefsURL)) as? [String: Any])
    let profile = try #require(state["profile"] as? [String: Any])
    let defaults = try #require(profile["default_content_setting_values"] as? [String: Any])
    #expect(defaults["webid-api"] as? Int == 2)
  }
}
