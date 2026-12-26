// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

protocol SpotlightIndex: Sendable {
  func delete(domains: [String]) async throws
  func delete(identifiers: [String]) async throws
  func index(_ items: [SpotlightItem]) async throws
}

struct SystemSpotlightIndex: SpotlightIndex {
  func delete(domains: [String]) async throws {
    try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: domains)
  }

  func delete(identifiers: [String]) async throws {
    try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identifiers)
  }

  func index(_ items: [SpotlightItem]) async throws {
    let searchable = items.map { item in
      let attributes = CSSearchableItemAttributeSet(contentType: .item)
      attributes.title = item.title
      attributes.contentDescription = item.detail
      let result = CSSearchableItem(
        uniqueIdentifier: item.destination.identifier,
        domainIdentifier: item.destination.domain, attributeSet: attributes)
      result.expirationDate = .distantFuture
      return result
    }
    try await CSSearchableIndex.default().indexSearchableItems(searchable)
  }
}

struct SpotlightItem: Equatable, Sendable {
  let destination: SpotlightDestination
  let title: String
  let detail: String
}

/// Only the validated, shared workspace feeds this index. No renderer, history or private
/// window callbacks can publish a page. Spotlight receives names and hosts, never page URLs.
@MainActor
final class ShaarSpotlightIndexer {
  nonisolated static let tabLimit = 200
  nonisolated static let batchSize = 100

  private let index: any SpotlightIndex
  private let delay: Duration
  private var owners: Set<SpotlightDestination> = []
  private var pending: BrowserWorkspace?
  private var published: [SpotlightDestination: SpotlightItem]?
  private var timer: Task<Void, Never>?
  private var writer: Task<Void, Never>?
  private var removalPending = false

  init(index: any SpotlightIndex, delay: Duration = .milliseconds(400)) {
    self.index = index
    self.delay = delay
  }

  func schedule(_ workspace: BrowserWorkspace, change: WorkspaceChange = .structure) {
    pending = workspace
    if change == .structure {
      let current = Set(workspace.catalog.spaces.map(SpotlightDestination.init))
        .union(workspace.catalog.favorites.map(SpotlightDestination.init))
      let removed = !owners.isSubset(of: current)
      owners = current
      if removed {
        removalPending = true
        timer?.cancel()
        timer = nil
        startWriter()
        return
      }
    }
    // A fixed coalescing window also bounds the delay during continuous navigation.
    if timer == nil && !removalPending { scheduleTimer(after: delay) }
  }

  private func scheduleTimer(after delay: Duration) {
    timer = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      self?.timer = nil
      self?.startWriter()
    }
  }

  /// Never race a deletion against an older, suspended insertion.
  private func startWriter() {
    guard writer == nil else { return }
    writer = Task {
      defer { writer = nil }
      while timer == nil, let snapshot = pending {
        pending = nil
        removalPending = false
        do {
          published = try await Self.reconcile(snapshot, previous: published, index: index)
        } catch {
          // A batch may have partially succeeded. Rebuild just our domain on the next pass.
          published = nil
          if pending == nil {
            pending = snapshot
            scheduleTimer(after: .seconds(10))
          }
        }
      }
    }
  }

  func flush() async {
    timer?.cancel()
    timer = nil
    startWriter()
    await writer?.value
  }

  func waitForWrites() async {
    await writer?.value
  }

  @concurrent private static func reconcile(
    _ workspace: BrowserWorkspace, previous: [SpotlightDestination: SpotlightItem]?,
    index: any SpotlightIndex
  ) async throws -> [SpotlightDestination: SpotlightItem] {
    if previous == nil {
      // Reconcile interrupted writes and removals from earlier launches.
      try await index.delete(domains: [SpotlightDestination.root])
    }
    let items = items(in: workspace)
    let current = Dictionary(uniqueKeysWithValues: items.map { ($0.destination, $0) })
    if let previous {
      let profiles = Set(workspace.catalog.profiles.map(\.id))
      var domains: Set<String> = []
      var identifiers: [String] = []
      for target in previous.keys where current[target] == nil {
        if !profiles.contains(target.profileID) {
          domains.insert(target.profileDomain)
        } else if let space = target.space, current[space] == nil {
          domains.insert(space.domain)
        } else {
          identifiers.append(target.identifier)
        }
      }
      if !domains.isEmpty { try await index.delete(domains: Array(domains)) }
      if !identifiers.isEmpty { try await index.delete(identifiers: identifiers) }
    }
    let changed = items.filter { previous?[$0.destination] != $0 }
    for offset in stride(from: 0, to: changed.count, by: batchSize) {
      try await index.index(Array(changed[offset...].prefix(batchSize)))
    }
    return current
  }

  private nonisolated static func items(in workspace: BrowserWorkspace) -> [SpotlightItem] {
    let catalog = workspace.catalog
    let profiles = Dictionary(uniqueKeysWithValues: catalog.profiles.map { ($0.id, $0.name) })
    let activeProfiles = Set(catalog.spaces.map(\.profileID))
    var items = catalog.spaces.map {
      SpotlightItem(
        destination: SpotlightDestination($0), title: $0.name, detail: profiles[$0.profileID] ?? "")
    }
    for favorite in catalog.favorites
    where activeProfiles.contains(favorite.profileID)
      && NavigationInput.isWebURL(favorite.originalURL)
    {
      items.append(
        SpotlightItem(
          destination: SpotlightDestination(favorite), title: favorite.title,
          detail: favorite.originalURL.host() ?? ""))
    }

    // Prefer the focused window and each Space's selected tab, then shared pins and other tabs.
    // A pin has a different native tab ID in every window but only one catalog definition.
    let windows = workspace.windows.sorted {
      $0.id == workspace.focusedWindowID && $1.id != workspace.focusedWindowID
    }
    var seen: Set<SpotlightDestination> = []
    func append(_ tab: BrowserTab, in space: BrowserSpace, pinID: UUID? = nil) {
      guard seen.count < tabLimit, NavigationInput.isWebURL(tab.url) else { return }
      let target = SpotlightDestination(
        profileID: space.profileID, kind: pinID == nil ? .tab : .pin,
        id: pinID ?? tab.id, spaceID: space.id)
      guard seen.insert(target).inserted else { return }
      items.append(
        SpotlightItem(
          destination: target, title: tab.displayName,
          detail: space.name + " · " + (tab.url.host() ?? "")))
    }
    for window in windows {
      let session = window.session
      for space in [session.selectedSpace] + session.spaces where seen.count < tabLimit {
        guard let id = space.selectedTabID, let tab = space.tabs.first(where: { $0.id == id }),
          !tab.isPinned
        else { continue }
        append(tab, in: space)
      }
    }
    for space in catalog.spaces {
      for pin in space.tabs {
        if seen.count == tabLimit { return items }
        append(pin, in: space, pinID: pin.id)
      }
    }
    for window in windows {
      for space in window.session.spaces {
        for tab in space.tabs {
          if seen.count == tabLimit { return items }
          if !tab.isPinned { append(tab, in: space) }
        }
      }
    }
    return items
  }
}
