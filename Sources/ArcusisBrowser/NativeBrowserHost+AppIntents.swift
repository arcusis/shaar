// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension NativeBrowserHost: ShaarIntentHost {
  private func requireRunningBrowser() throws {
    guard !events.runtime.isQuitting, !events.router.isQuitting else {
      throw ShaarIntentError.unavailable
    }
  }

  /// Private windows have their own stores and can share a profile ID with an ordinary window.
  /// Resolve only the shared catalog, without inspecting any window's pages.
  func intentSpaces() throws -> [ShaarSpaceEntity] {
    try requireRunningBrowser()
    let catalog = workspace.workspace.catalog
    let profiles = Dictionary(uniqueKeysWithValues: catalog.profiles.map { ($0.id, $0.name) })
    return catalog.spaces.compactMap { space in
      guard let profile = profiles[space.profileID] else { return nil }
      return ShaarSpaceEntity(id: space.id, name: space.name, profileName: profile)
    }
  }

  func selectIntentSpace(_ id: UUID, opening url: URL?, foreground: Bool) throws {
    try requireRunningBrowser()
    if let url, IncomingURLPolicy.url(from: url.absoluteString) == nil {
      throw ShaarIntentError.invalidURL
    }
    let workspace = self.workspace.workspace
    guard workspace.catalog.spaces.contains(where: { $0.id == id }) else {
      throw ShaarIntentError.missingSpace
    }

    let context: NativeBrowserContext
    if let existing = activeContext
      ?? workspace.focusedWindowID.flatMap({ self.contexts[$0] })
      ?? contexts.values.first
    {
      context = existing
    } else {
      // A background Focus change must never open a window or take the keyboard.
      guard foreground else { return }
      guard let window = try? newWindow(), let created = contexts[window] else {
        throw ShaarIntentError.unavailable
      }
      context = created
    }
    let store = context.store
    guard !store.isPrivate, !context.engine.isClosed, store.sheet == nil,
      self.workspace.stores[context.id] === store,
      store.session.spaces.contains(where: { $0.id == id })
    else { throw ShaarIntentError.unavailable }

    if let url {
      guard store.openTab(url, in: id, isSelected: true) != nil else {
        throw ShaarIntentError.invalidURL
      }
      store.closeLibraryDrawer()
      store.dismissCommand()
    } else {
      store.perform(.space(id))
    }
    if foreground { bringForward(context) }
  }
}
