// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebKit

/// Website data for WebKit pages: one lasting store per profile, one temporary store per private
/// window.
@MainActor
final class WebKitStores {
  private var privateStores: [String: WKWebsiteDataStore] = [:]
  private let profileStore: (UUID) -> WKWebsiteDataStore

  /// Tests pass their own `profileStore`, so they leave nothing on disk.
  init(
    profileStore: @escaping (UUID) -> WKWebsiteDataStore = {
      WKWebsiteDataStore(forIdentifier: $0)
    }
  ) {
    self.profileStore = profileStore
  }

  func store(forProfile profileID: UUID) -> WKWebsiteDataStore {
    profileStore(profileID)
  }

  /// Lives in memory only. Every page of the same private window shares it.
  func privateStore(forWindow windowID: String) -> WKWebsiteDataStore {
    if let store = privateStores[windowID] { return store }
    let store = WKWebsiteDataStore.nonPersistent()
    privateStores[windowID] = store
    return store
  }

  func endPrivateWindow(_ windowID: String) {
    privateStores[windowID] = nil
  }

  /// Deletes everything WebKit saved for the profile. Fails while one of its pages is open.
  /// The data goes first: WebKit can keep cookies in memory after it deletes the store's files.
  static func removeStore(forProfile profileID: UUID) async throws {
    await WKWebsiteDataStore(forIdentifier: profileID).removeData(
      ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    try await WKWebsiteDataStore.remove(forIdentifier: profileID)
  }
}
