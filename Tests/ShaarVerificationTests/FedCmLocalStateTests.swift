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
    let namedDir = root.appending(
      path: "Profile \(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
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

    #expect(ARCDisableFedCm(root, 18))

    let defaultState = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: defaultPrefsURL)) as? [String: Any])
    let defaultProfile = try #require(defaultState["profile"] as? [String: Any])
    let defaultSettings = try #require(
      defaultProfile["default_content_setting_values"] as? [String: Any])
    #expect(defaultSettings["webid_api"] as? Int == 2)
    #expect(defaultSettings["webid-api"] == nil)
    #expect(defaultSettings["notifications"] as? Int == 2)
    #expect(defaultProfile["name"] as? String == "Personal")
    #expect(defaultState["keep"] as? Bool == true)

    let namedState = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: namedPrefsURL)) as? [String: Any])
    let namedProfile = try #require(namedState["profile"] as? [String: Any])
    let namedSettings = try #require(
      namedProfile["default_content_setting_values"] as? [String: Any])
    #expect(namedSettings["webid_api"] as? Int == 2)
    #expect(namedState["keep"] as? String == "named")

    let settled = try Data(contentsOf: defaultPrefsURL)
    #expect(ARCDisableFedCm(root, 18))
    #expect(try Data(contentsOf: defaultPrefsURL) == settled)
  }

  @Test func engineGuardPreservesChoicesAndSkipsNewPreferences() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = FileManager.default
    let profileID = UUID().uuidString
    let profile = root.appending(path: "Profile \(profileID.lowercased())")
    let preferences = profile.appending(path: "Preferences")
    let original = Data(#"{"profile":{"default_content_setting_values":{"webid_api":1}}}"#.utf8)
    try files.createDirectory(at: profile, withIntermediateDirectories: false)
    try original.write(to: preferences)
    let defaultDir = root.appending(path: "Default")
    try files.createDirectory(at: defaultDir, withIntermediateDirectories: false)

    #expect(ARCDisableFedCm(root, 19))
    #expect(!files.fileExists(atPath: defaultDir.appending(path: "Preferences").path))
    #expect(ARCPrepareFedCmForProfile(root, profileID, 19))
    #expect(try Data(contentsOf: preferences) == original)

    let newID = UUID().uuidString
    let newProfile = root.appending(path: "Profile \(newID.lowercased())")
    #expect(ARCPrepareFedCmForProfile(root, newID, 19))
    #expect(!files.fileExists(atPath: newProfile.appending(path: "Preferences").path))
    #expect(!ARCPrepareFedCmForProfile(root, "backup", 19))
  }

  @Test func leavesPreferencesUntouchedWhenProfileEntryIsNotAnObject() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let defaultDir = root.appending(path: "Default", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
    let prefsURL = defaultDir.appending(path: "Preferences")
    let original = Data(#"{"profile": "invalid"}"#.utf8)
    try original.write(to: prefsURL)

    #expect(!ARCDisableFedCm(root, 18))
    #expect(try Data(contentsOf: prefsURL) == original)
  }

  @Test func blocksWebIdApiInNewlyCreatedProfileDirectoryMidSession() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let profileID = UUID().uuidString
    let newProfile = root.appending(
      path: "Profile \(profileID.lowercased())", directoryHint: .isDirectory)

    #expect(ARCPrepareFedCmForProfile(root, profileID, 18))

    let prefsURL = newProfile.appending(path: "Preferences")
    let state = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: prefsURL)) as? [String: Any])
    let profile = try #require(state["profile"] as? [String: Any])
    let defaults = try #require(profile["default_content_setting_values"] as? [String: Any])
    #expect(defaults["webid_api"] as? Int == 2)
  }

  @Test func staleHyphenatedKeyDoesNotSatisfyChromiumsUnderscoredPreference() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "Default")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let url = directory.appending(path: "Preferences")
    try Data(#"{"profile":{"default_content_setting_values":{"webid-api":2}}}"#.utf8).write(to: url)

    #expect(ARCDisableFedCm(root, 18))

    let prefs = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary)
    let defaults = try #require(
      prefs.value(forKeyPath: "profile.default_content_setting_values") as? [String: Int])
    #expect(defaults["webid_api"] == 2)
    #expect(defaults["webid-api"] == 2)
  }

  @Test func leavesUnrelatedDirectoriesAndMissingDefaultAlone() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let other = root.appending(path: "Profile backup")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
    let url = other.appending(path: "Preferences")
    let original = Data(#"{"keep":true}"#.utf8)
    try original.write(to: url)

    #expect(ARCDisableFedCm(root, 18))
    #expect(try Data(contentsOf: url) == original)
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Default").path))
    #expect(!ARCPrepareFedCmForProfile(root, "backup", 18))
  }

  @Test func neverReplacesExistingPreferencesAfterEngineStart() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let profileID = UUID().uuidString
    #expect(ARCPrepareFedCmForProfile(root, profileID, 18))
    let url = root.appending(path: "Profile \(profileID.lowercased())/Preferences")
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

    let original = Data(#"{"profile":{"default_content_setting_values":{"webid_api":1}}}"#.utf8)
    try original.write(to: url)
    #expect(ARCPrepareFedCmForProfile(root, profileID, 18))
    #expect(try Data(contentsOf: url) == original)
  }

  @Test func rejectsUnreadableFilesWithoutReplacingThem() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = FileManager.default
    let profileID = UUID().uuidString
    let profile = root.appending(path: "Profile \(profileID.lowercased())")
    try files.createDirectory(at: profile, withIntermediateDirectories: false)
    let preferences = profile.appending(path: "Preferences")
    let localState = root.appending(path: "Local State")
    let original = Data(#"{"keep":true}"#.utf8)
    for url in [preferences, localState] {
      try original.write(to: url)
      try files.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
    }
    guard !files.isReadableFile(atPath: preferences.path) else { return }

    #expect(!ARCDisableFedCm(root, 18))
    #expect(!ARCPrepareFedCmForProfile(root, profileID, 18))
    #expect(!ARCPrepareFedCmForProfile(root, profileID, 19))
    #expect(!ARCDisableBackgroundMode(root))
    #expect(!ARCDisableHttpsFirstDialog(root))
    for url in [preferences, localState] {
      try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      #expect(try Data(contentsOf: url) == original)
    }
  }

  @Test func rejectsLinkedProfileAndPreferencesPaths() throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = FileManager.default
    let profileID = UUID().uuidString
    let profile = root.appending(path: "Profile \(profileID.lowercased())")
    let other = root.appending(path: "Other")
    try files.createDirectory(at: other, withIntermediateDirectories: false)
    try files.createSymbolicLink(at: profile, withDestinationURL: other)

    #expect(!ARCDisableFedCm(root, 18))
    #expect(!ARCPrepareFedCmForProfile(root, profileID, 18))
    #expect(!ARCPrepareFedCmForProfile(root, profileID, 19))
    #expect(try files.contentsOfDirectory(atPath: other.path).isEmpty)

    try files.removeItem(at: profile)
    try files.createDirectory(at: profile, withIntermediateDirectories: false)
    let preferences = profile.appending(path: "Preferences")
    let target = other.appending(path: "Preferences")
    let original = Data(#"{"keep":true}"#.utf8)
    try original.write(to: target)
    try files.createSymbolicLink(at: preferences, withDestinationURL: target)

    #expect(!ARCDisableFedCm(root, 18))
    #expect(!ARCPrepareFedCmForProfile(root, profileID, 18))
    #expect(!ARCPrepareFedCmForProfile(root, profileID, 19))
    #expect(try files.destinationOfSymbolicLink(atPath: preferences.path) == target.path)
    #expect(try Data(contentsOf: target) == original)
  }
}
