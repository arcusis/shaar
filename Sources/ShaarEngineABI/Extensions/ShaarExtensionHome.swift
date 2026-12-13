// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The global extensions and their one browser-wide toolbar pin order.
public struct ShaarExtensionCatalogSnapshot: Equatable, Sendable {
  public let ids: [String]
  public let pinned: [String]

  public init(ids: [String], pinned: [String]) {
    self.ids = ids
    self.pinned = pinned
  }
}

/// Browser-owned install intents for global extensions. Chromium still owns each
/// profile's extension instance, update policy, enable flag, and private-window access.
public actor ShaarExtensionHome {
  private struct Catalog: Codable {
    let schemaVersion: Int
    let intents: [Intent]
    /// Toolbar pins shared by every profile, in pin order. Absent in files written before
    /// global pins existed, which load as "nothing pinned".
    let pinned: [String]?
  }

  private struct Intent: Codable {
    let id: String
    let approvedVersion: String
  }

  private let fileURL: URL
  private let adapter: ShaarExtensionsAdapter
  private var versions: [String: String]
  private var pinned: [String]
  /// False only for a catalog written before global pins existed, until legacy pins are adopted.
  private var pinsRecorded: Bool

  public init(fileURL: URL, adapter: ShaarExtensionsAdapter) throws {
    self.fileURL = fileURL
    self.adapter = adapter
    if FileManager.default.fileExists(atPath: fileURL.path) {
      let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: fileURL))
      guard catalog.schemaVersion == 2,
        catalog.intents.allSatisfy({
          Self.validID($0.id) && ShaarExtensionsAdapter.isValidVersion($0.approvedVersion)
        }),
        Set(catalog.intents.map(\.id)).count == catalog.intents.count
      else { throw ShaarExtensionsAdapterError.invalidResponse("invalid shared extension catalog") }
      versions = Dictionary(
        uniqueKeysWithValues: catalog.intents.map { ($0.id, $0.approvedVersion) })
      pinned = Self.pins(catalog.pinned ?? [], in: versions)
      pinsRecorded = catalog.pinned != nil
    } else {
      versions = [:]
      pinned = []
      pinsRecorded = true
    }
  }

  public var extensionIDs: [String] { versions.keys.sorted() }

  public var snapshot: ShaarExtensionCatalogSnapshot {
    ShaarExtensionCatalogSnapshot(ids: extensionIDs, pinned: pinned)
  }

  /// Persist the approved intent before fan-out so a crash or partial failure
  /// can be retried for current and future regular profiles.
  public func recordApprovedInstall(
    _ extensionID: String, approvedVersion: String, profileIDs: [UUID]
  ) async throws -> ShaarSharedInstallResult {
    guard Self.validID(extensionID) else { throw ShaarExtensionsAdapterError.invalidExtensionID }
    guard ShaarExtensionsAdapter.isValidVersion(approvedVersion) else {
      throw ShaarExtensionsAdapterError.invalidApprovedVersion
    }
    var confirmed = false
    for profileID in Set(profileIDs) {
      guard let installed = try? await adapter.list(profileID: profileID) else { continue }
      if installed.contains(where: {
        $0.id == extensionID && $0.version == approvedVersion && $0.fromWebStore
      }) {
        confirmed = true
        break
      }
    }
    guard confirmed else { throw ShaarExtensionsAdapterError.installNotConfirmed }
    let previous = versions
    versions[extensionID] = approvedVersion
    do { try save() } catch {
      versions = previous
      throw error
    }
    return await adapter.installAcrossProfiles(
      extensionID: extensionID, approvedVersion: approvedVersion, profileIDs: profileIDs)
  }

  /// Stop managing an extension. Profiles keep their installed copy; the browser just no longer
  /// installs it in new or reopened profiles and no longer shares its pin.
  public func removeApprovedInstall(_ extensionID: String) throws {
    guard versions[extensionID] != nil else { return }
    let previousVersions = versions
    let previousPins = pinned
    versions[extensionID] = nil
    pinned.removeAll { $0 == extensionID }
    do { try save() } catch {
      versions = previousVersions
      pinned = previousPins
      throw error
    }
  }

  /// One-time upgrade for a catalog that predates global pins: extensions the user had pinned in
  /// any profile become globally pinned, so no toolbar pin disappears. Later calls do nothing.
  public func adoptLegacyPins(_ ids: [String]) throws {
    guard !pinsRecorded else { return }
    let previous = pinned
    pinned = Self.pins(ids, in: versions)
    do { try save() } catch {
      pinned = previous
      throw error
    }
    pinsRecorded = true
  }

  /// Replace the browser-wide toolbar pins. IDs that are not global are ignored.
  public func setPinned(_ ids: [String]) throws {
    let previous = pinned
    pinned = Self.pins(ids, in: versions)
    guard pinned != previous else { return }
    do { try save() } catch {
      pinned = previous
      throw error
    }
  }

  /// Call after a regular profile opens and on retry. The native install is
  /// idempotent and must preserve that profile's existing enable state.
  public func reconcile(profileID: UUID) async -> ShaarSharedInstallResult {
    var failed = Set<UUID>()
    var pending = Set<UUID>()
    for result in await reconcileDetails(profileID: profileID).values {
      failed.formUnion(result.failed)
      pending.formUnion(result.pending)
    }
    let installed: Set<UUID> =
      failed.isEmpty && pending.isEmpty && !versions.isEmpty
      ? [profileID] : []
    return ShaarSharedInstallResult(installed: installed, failed: failed, pending: pending)
  }

  public func reconcileDetails(profileID: UUID) async -> [String: ShaarSharedInstallResult] {
    var details: [String: ShaarSharedInstallResult] = [:]
    for (id, approvedVersion) in versions.sorted(by: { $0.key < $1.key }) {
      guard !Task.isCancelled else { return details }
      let result = await adapter.installAcrossProfiles(
        extensionID: id, approvedVersion: approvedVersion, profileIDs: [profileID])
      details[id] = result
    }
    return details
  }

  private func save() throws {
    let intents = versions.sorted { $0.key < $1.key }.map {
      Intent(id: $0.key, approvedVersion: $0.value)
    }
    let data = try JSONEncoder().encode(Catalog(schemaVersion: 2, intents: intents, pinned: pinned))
    try data.write(to: fileURL, options: .atomic)
  }

  /// Keeps first occurrences of IDs that are in the catalog, so a stale or doubled pin cannot load.
  private static func pins(_ ids: [String], in versions: [String: String]) -> [String] {
    var seen = Set<String>()
    return ids.filter { versions[$0] != nil && seen.insert($0).inserted }
  }

  private static func validID(_ id: String) -> Bool {
    id.utf8.count == 32 && id.utf8.allSatisfy { (97...112).contains(Int($0)) }
  }
}
