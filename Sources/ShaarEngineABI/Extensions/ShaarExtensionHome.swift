// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The global extensions and their one browser-wide toolbar pin order.
public struct ShaarExtensionCatalogSnapshot: Equatable, Sendable {
  public let ids: [String]
  public let pinned: [String]
  /// Profiles that removed a global extension on purpose, by extension ID.
  public let optOuts: [String: Set<UUID>]

  public init(ids: [String], pinned: [String], optOuts: [String: Set<UUID>] = [:]) {
    self.ids = ids
    self.pinned = pinned
    self.optOuts = optOuts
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
    /// Profile IDs that removed a global extension, by extension ID. Absent in older files.
    let optOuts: [String: [String]]?
  }

  private struct Intent: Codable {
    let id: String
    let approvedVersion: String
  }

  private let fileURL: URL
  private let adapter: ShaarExtensionsAdapter
  private var versions: [String: String]
  private var pinned: [String]
  /// Profiles that removed a global extension in that profile only. Reconcile skips them, so
  /// the extension stays removed there while every other profile keeps it.
  private var optOuts: [String: Set<UUID>]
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
      optOuts = Self.optOuts(catalog.optOuts ?? [:], in: versions)
    } else {
      versions = [:]
      pinned = []
      optOuts = [:]
      pinsRecorded = true
    }
  }

  public var extensionIDs: [String] { versions.keys.sorted() }

  public var snapshot: ShaarExtensionCatalogSnapshot {
    ShaarExtensionCatalogSnapshot(ids: extensionIDs, pinned: pinned, optOuts: optOuts)
  }

  public func isOptedOut(_ extensionID: String, profileID: UUID) -> Bool {
    optOuts[extensionID]?.contains(profileID) == true
  }

  /// Remember that a profile removed a global extension, so reconcile leaves it removed there.
  public func optOut(_ extensionID: String, profileID: UUID) throws {
    guard versions[extensionID] != nil else { return }
    try changeOptOuts { $0[extensionID, default: []].insert(profileID) }
  }

  /// Let reconcile install the extension in a profile again.
  public func clearOptOut(_ extensionID: String, profileID: UUID) throws {
    guard isOptedOut(extensionID, profileID: profileID) else { return }
    try changeOptOuts {
      $0[extensionID]?.remove(profileID)
      if $0[extensionID]?.isEmpty == true { $0[extensionID] = nil }
    }
  }

  private func changeOptOuts(_ change: (inout [String: Set<UUID>]) -> Void) throws {
    let previous = optOuts
    change(&optOuts)
    do { try save() } catch {
      optOuts = previous
      throw error
    }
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
    let targets = profileIDs.filter { !isOptedOut(extensionID, profileID: $0) }
    return await adapter.installAcrossProfiles(
      extensionID: extensionID, approvedVersion: approvedVersion, profileIDs: targets)
  }

  /// Stop managing an extension. Profiles keep their installed copy; the browser just no longer
  /// installs it in new or reopened profiles, no longer shares its pin and forgets which
  /// profiles had removed it.
  public func removeApprovedInstall(_ extensionID: String) throws {
    guard versions[extensionID] != nil else { return }
    let previousVersions = versions
    let previousPins = pinned
    let previousOptOuts = optOuts
    versions[extensionID] = nil
    pinned.removeAll { $0 == extensionID }
    optOuts[extensionID] = nil
    do { try save() } catch {
      versions = previousVersions
      pinned = previousPins
      optOuts = previousOptOuts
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
      guard !isOptedOut(id, profileID: profileID) else { continue }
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
    let catalog = Catalog(
      schemaVersion: 2, intents: intents, pinned: pinned, optOuts: Self.encodedOptOuts(optOuts))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(catalog).write(to: fileURL, options: .atomic)
  }

  private static func encodedOptOuts(_ optOuts: [String: Set<UUID>]) -> [String: [String]]? {
    let encoded = optOuts.mapValues { $0.map(\.uuidString).sorted() }.filter { !$0.value.isEmpty }
    return encoded.isEmpty ? nil : encoded
  }

  /// Keeps opt-outs for catalog IDs with readable profile IDs, so a stale entry cannot linger.
  private static func optOuts(
    _ stored: [String: [String]], in versions: [String: String]
  ) -> [String: Set<UUID>] {
    var result: [String: Set<UUID>] = [:]
    for (id, profiles) in stored where versions[id] != nil {
      let ids = Set(profiles.compactMap { UUID(uuidString: $0) })
      if !ids.isEmpty { result[id] = ids }
    }
    return result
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
