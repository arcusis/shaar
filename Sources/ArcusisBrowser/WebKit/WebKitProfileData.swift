// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import WebKit

/// The kinds of website data that Shaar offers to clear.
enum WebKitDataKind: CaseIterable {
  case cookies, siteData, cache

  static let cacheTypes: Set<String> = [
    WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
  ]

  @MainActor var types: Set<String> {
    switch self {
    case .cookies: [WKWebsiteDataTypeCookies]
    case .siteData: WKWebsiteDataStore.allWebsiteDataTypes().subtracting(Self.cacheTypes)
    case .cache: Self.cacheTypes
    }
  }
}

/// Clears and deletes what WebKit saved for profiles. A profile that never used WebKit has no
/// store, and nothing here creates one for it.
@MainActor
struct WebKitProfileData {
  var savedStores: () async -> [UUID] = Self.storesOnDisk
  var store: (UUID) -> WKWebsiteDataStore = { WKWebsiteDataStore(forIdentifier: $0) }
  var removeStore: (UUID) async throws -> Void = WebKitStores.removeStore(forProfile:)

  /// WebKit crashes when this is its first question in the process. Making a store starts it, and a
  /// temporary one leaves nothing on disk.
  private static func storesOnDisk() async -> [UUID] {
    _ = WKWebsiteDataStore.nonPersistent()
    return await WKWebsiteDataStore.allDataStoreIdentifiers
  }

  /// Clears everything of this kind, or only what belongs to one site.
  func clear(_ kind: WebKitDataKind, of profileID: UUID, site: String? = nil) async {
    guard await savedStores().contains(profileID) else { return }
    let store = store(profileID)
    guard let site else {
      await store.removeData(ofTypes: kind.types, modifiedSince: .distantPast)
      return
    }
    // WebKit leaves the cookies alone when a site's record is removed for that kind only.
    if kind == .cookies { return await clearCookies(sentTo: site, in: store) }
    let records = await store.dataRecords(ofTypes: kind.types)
      .filter { Self.record($0.displayName, holdsDataOf: site) }
    await store.removeData(ofTypes: kind.types, for: records)
  }

  /// Clears WebKit's data also when Chromium fails to clear its own, and then reports that error.
  func clear(
    _ kind: WebKitDataKind, of profileID: UUID, site: String? = nil,
    inChromium: () async throws -> Void
  ) async throws {
    let failure = await Self.failure(of: inChromium)
    await clear(kind, of: profileID, site: site)
    if let failure { throw failure }
  }

  private static func failure(of work: () async throws -> Void) async -> (any Error)? {
    do {
      try await work()
      return nil
    } catch {
      return error
    }
  }

  private func clearCookies(sentTo host: String, in store: WKWebsiteDataStore) async {
    let cookies = store.httpCookieStore
    for cookie in await cookies.allCookies() {
      let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
      if Self.record(domain, holdsDataOf: host) { await cookies.deleteCookie(cookie) }
    }
  }

  /// WebKit names a record after the end of the host, such as `example.com`.
  nonisolated static func record(_ name: String, holdsDataOf host: String) -> Bool {
    let name = name.lowercased()
    let host = host.lowercased()
    return host == name || host.hasSuffix("." + name)
  }

  /// Deletes the stores of deleted profiles, also those that an earlier try had to leave behind.
  /// Never touches the store of a profile that exists.
  func removeDeletedStores(
    noting preferences: BrowserPreferencesStore, profileExists: (UUID) -> Bool
  ) async {
    let waiting = preferences.webKit.storesToRemove
    guard !waiting.isEmpty else { return }
    let saved = Set(await savedStores())
    for id in waiting {
      if saved.contains(id), !profileExists(id) {
        do { try await removeStore(id) } catch { continue }
      }
      preferences.updateWebKit { $0.storesToRemove.remove(id) }
    }
  }
}
