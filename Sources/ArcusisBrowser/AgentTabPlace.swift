// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol

  /// Where a tab is.
  @MainActor
  struct AgentTabPlace {
    let context: NativeBrowserContext
    let tab: BrowserTab
    let profileID: UUID
    /// None for a favorite. It belongs to a profile, not to a space.
    let space: BrowserSpace?

    /// AI control reads and uses pages through Chromium only.
    var usesWebKit: Bool { context.engine.webKitTabs.page(tab.id) != nil }
    var usesNativeFileViewer: Bool { context.engine.nativeFileTabs.page(tab.id) != nil }

    var hasCrashed: Bool { context.store.rendererFailures[tab.id] != nil }

    var target: AgentEngineTarget {
      AgentEngineTarget(
        tabID: tab.id.uuidString, profileID: profileID.uuidString, windowID: context.nativeID)
    }
  }

  // Finds what an agent names. Only ordinary windows are looked at.
  extension AgentTabs {
    func openBrowser() throws -> NativeBrowserHost {
      guard let browser, !browser.events.runtime.isQuitting else {
        throw AgentError.isClosing
      }
      return browser
    }

    func openWindows() throws -> [NativeBrowserContext] {
      let browser = try openBrowser()
      return browser.workspace.workspace.windows.compactMap { browser.contexts[$0.id] }
        .filter { !$0.engine.isClosed && !$0.engine.hasLeftScreen }
    }

    /// The window the user works in, or worked in last.
    func frontWindow() throws -> NativeBrowserContext? {
      let browser = try openBrowser()
      let windows = try openWindows()
      let last = windows.first { $0.id == browser.workspace.workspace.focusedWindowID }
      return browser.activeContext ?? last ?? windows.first
    }

    func window(_ id: String) throws -> NativeBrowserContext {
      guard let window = try openWindows().first(where: { $0.id == UUID(uuidString: id) }) else {
        throw AgentError(.windowNotFound, "There is no such window. See shaar window list.")
      }
      return window
    }

    func profile(_ name: String) throws -> BrowserProfile {
      let profiles = try openBrowser().workspace.workspace.catalog.profiles
      return try only(
        profiles, named: name, id: \.id, name: \.name, orElse: .profileNotFound,
        "a profile. See shaar profiles")
    }

    func space(_ name: String, in spaces: [BrowserSpace]) throws -> BrowserSpace {
      try only(
        spaces, named: name, id: \.id, name: \.name, orElse: .invalidArgument,
        "a space of this profile. See shaar profiles")
    }

    /// A folder and the Space it is in.
    func folder(
      _ name: String, in spaces: [BrowserSpace]
    ) throws -> (BrowserFolder, BrowserSpace) {
      let folders = spaces.flatMap { space in space.folders.map { ($0, space) } }
      return try only(
        folders, named: name, id: { $0.0.id }, name: { $0.0.name }, orElse: .invalidArgument,
        "a folder there. See shaar profiles")
    }

    /// An id fits one thing. A name may fit several, and then only the id says which.
    func only<Item>(
      _ items: [Item], named name: String, id: (Item) -> UUID, name itsName: (Item) -> String,
      orElse code: AgentErrorCode, _ what: String
    ) throws -> Item {
      if let item = items.first(where: { id($0) == UUID(uuidString: name) }) { return item }
      let named = items.filter { itsName($0).localizedCaseInsensitiveCompare(name) == .orderedSame }
      guard let item = named.first else {
        throw AgentError(code, "\(name) is not \(what).")
      }
      guard named.count == 1 else {
        throw AgentError(.invalidArgument, "Several are called \(name). Use the id.")
      }
      return item
    }

    /// None for a page that is not on the screen, or if the user does not want to see it.
    func pointer(for request: AgentRequest, in target: AgentEngineTarget) -> AgentPointer? {
      guard AgentPointers.shared.isOn, let place = try? place(of: target.tabID),
        place.context.store.visiblePageIDs.contains(place.tab.id)
      else { return nil }
      return AgentPointer(
        pointers: .shared, tab: place.tab.id, agent: String((request.agent ?? "").prefix(40)))
    }

    /// Every tab of a window, also favorites and tabs without a page.
    func allTabs(of window: NativeBrowserContext) -> [UUID] {
      let session = window.store.session
      return session.spaces.flatMap(\.tabs).map(\.id) + session.favoritePages.map(\.tab.id)
    }

    /// A tab that is gone for good is not kept as taken back. One of a window that closes can return.
    func forgetClosedTabs() throws {
      guard !inUse.stopped.isEmpty else { return }
      inUse.keepStopped(only: Set(try openBrowser().contexts.values.flatMap(allTabs)))
    }

    func place(of tab: String?) throws -> AgentTabPlace {
      guard let id = tab.flatMap(UUID.init(uuidString:)) else { throw Self.noSuchTab(tab) }
      return try place(of: id)
    }

    func place(of id: UUID) throws -> AgentTabPlace {
      for context in try openWindows() {
        let session = context.store.session
        guard let tab = session.page(forTabID: id)?.tab,
          let profileID = session.profileID(forTabID: id)
        else { continue }
        let space = session.spaces.first { $0.tabs.contains { $0.id == id } }
        return AgentTabPlace(context: context, tab: tab, profileID: profileID, space: space)
      }
      throw Self.noSuchTab(id.uuidString)
    }

    private static func noSuchTab(_ name: String?) -> AgentError {
      AgentError(.tabNotFound, "There is no tab \(name ?? "without an id"). See shaar tab list.")
    }
  }
#endif
