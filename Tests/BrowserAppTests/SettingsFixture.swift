// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI

@testable import ArcusisBrowser

/// Settings with invented profiles, Spaces and choices. Nothing is saved, and no engine runs.
@MainActor
enum SettingsFixture {
  static let names = ["Personal", "Work", "Studio", "Research", "Family", "Travel", "Club"]

  static func profiles(_ count: Int) -> [BrowserProfile] {
    let looks: [(SpaceTint?, String?)] = [
      (.ocean, "house.fill"), (.rose, "briefcase.fill"), (.forest, "paintpalette.fill"),
      (.lavender, "book.fill"), (nil, nil),
    ]
    return (0..<count).map { index in
      let look = looks[index % looks.count]
      let name = index < names.count ? names[index] : "Profile \(index + 1)"
      return BrowserProfile(name: name, tint: look.0, symbol: look.1)
    }
  }

  static func workspace(profiles: [BrowserProfile]) throws -> BrowserWorkspaceStore {
    let spaces = profiles.enumerated().flatMap { index, profile in
      (0...(index % 3)).map { number in
        BrowserSpace(
          profileID: profile.id, name: "\(profile.name) \(number + 1)", symbol: "book",
          tint: .ocean)
      }
    }
    return try BrowserWorkspaceStore(
      initialSession: BrowserSession(
        profiles: profiles, spaces: spaces, selectedSpaceID: spaces[0].id))
  }

  static func state(
    profiles count: Int = 3, runtime: ARCChromiumRuntime? = nil,
    backend: (any ProfileSettingsBackend)? = ProfileSettingsStub(),
    sharedExtensions: SharedExtensionSettingsModel? = nil, choosesDownloadFolder: Bool = false
  ) throws -> BrowserSettingsState {
    BrowserSettingsState(
      workspace: try workspace(profiles: profiles(count)), preferences: BrowserPreferencesStore(),
      runtime: runtime, profileBackend: backend, sharedExtensions: sharedExtensions,
      downloadDirectorySettingsEnabled: choosesDownloadFolder,
      applyDownloadDirectory: { _, folder in folder })
  }

  /// A state in which every page has something to show.
  static func fullState(profiles count: Int = 3) throws -> BrowserSettingsState {
    let backend = ProfileSettingsStub()
    let state = try state(
      profiles: count, runtime: SettingsRuntime(), backend: backend, choosesDownloadFolder: true)
    let catalog = state.workspace.workspace.catalog
    let first = catalog.profiles[0].id
    backend.cookiePolicies[first] = true
    backend.exceptions[first] = [
      "https://calls.example": [
        "camera": ["value": "allow", "isDefault": false],
        "microphone": ["value": "allow", "isDefault": false],
      ],
      "https://news.example": ["notifications": ["value": "block", "isDefault": false]],
    ]
    state.preferences.setAccount(
      ConnectedAccount(provider: .google, email: "alex@example.com", name: "Alex Example"),
      for: first)
    state.preferences.setMiniLinkSpaceID(catalog.spaces[1].id, forHost: "tickets.example")
    state.preferences.choosePageEngine(.webKit, forSite: "video.example", profileID: first)
    state.preferences.setDeveloperSimulation(
      DeveloperSimulation(device: .phone, network: .slow3G, colorScheme: .dark),
      on: "http://localhost:3000", for: first)
    return state
  }
}

/// An engine without extensions that lets the user choose how long history is kept.
final class SettingsRuntime: ARCChromiumRuntime {
  override var keepsHistoryForChosenTime: Bool { true }
  override var clearsRecentHistory: Bool { true }
  override var chromiumVersion: String { "159.0.8154.113" }
  override func downloadsDirectory(forProfileID profileID: String) -> URL? {
    URL(filePath: "/Users/example/Downloads", directoryHint: .isDirectory)
  }
  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }
  override func extensionsDirectory(forProfileID profileID: String) -> URL? { nil }
  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) { completion("[]") }
}
