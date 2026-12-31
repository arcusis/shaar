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

  /// Resolves the target regular window for external commands (App Intents and Zerm local link),
  /// enforcing running state, non-private window, open-engine, and no active modal sheet.
  func regularContextForExternalAction(foreground: Bool) throws -> NativeBrowserContext? {
    try requireRunningBrowser()
    let workspace = self.workspace.workspace
    let context: NativeBrowserContext
    if let existing = activeContext
      ?? workspace.focusedWindowID.flatMap({ self.contexts[$0] })
      ?? contexts.values.first
    {
      context = existing
    } else {
      // A background Focus change must never open a window or take the keyboard.
      guard foreground else { return nil }
      guard let window = try? newWindow(), let created = contexts[window] else {
        throw ShaarIntentError.unavailable
      }
      context = created
    }
    let store = context.store
    guard !store.isPrivate, !context.engine.isClosed, store.sheet == nil,
      self.workspace.stores[context.id] === store
    else { throw ShaarIntentError.unavailable }
    return context
  }

  func selectIntentSpace(_ id: UUID, opening url: URL?, foreground: Bool) throws {
    _ = try selectSpaceForExternalAction(id, opening: url, foreground: foreground)
  }

  @discardableResult
  func selectSpaceForExternalAction(_ id: UUID, opening url: URL?, foreground: Bool) throws -> UUID?
  {
    try requireRunningBrowser()
    if let url, IncomingURLPolicy.url(from: url.absoluteString) == nil {
      throw ShaarIntentError.invalidURL
    }
    let workspace = self.workspace.workspace
    guard workspace.catalog.spaces.contains(where: { $0.id == id }) else {
      throw ShaarIntentError.missingSpace
    }
    guard let context = try regularContextForExternalAction(foreground: foreground) else {
      return nil
    }
    let store = context.store
    guard store.session.spaces.contains(where: { $0.id == id }) else {
      throw ShaarIntentError.unavailable
    }

    var openedTabID: UUID?
    if let url {
      guard let tabID = store.openTab(url, in: id, isSelected: true) else {
        throw ShaarIntentError.invalidURL
      }
      openedTabID = tabID
      store.closeLibraryDrawer()
      store.dismissCommand()
    } else {
      store.perform(.space(id))
    }
    if foreground { bringForward(context) }
    return openedTabID
  }
}
