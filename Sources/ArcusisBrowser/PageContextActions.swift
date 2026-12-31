// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// One click, bound to the same tab, document, profile and regular or private window.
@MainActor
struct PageContextActions {
  private let clickID = UUID()
  private let target: SiteControlTarget
  private let connection: InspectorConnection
  private weak var store: BrowserStore?
  private weak var source: NSView?
  private let pasteboard: NSPasteboard
  #if !SHAAR_APPSTORE
    private typealias ReadAloudDependency = ZermReadAloudService
  #else
    private typealias ReadAloudDependency = Void
  #endif
  private let zermReadAloud: ReadAloudDependency
  private let currentTarget: () -> SiteControlTarget?

  #if !SHAAR_APPSTORE
    init?(
      engine: BrowserEngine, tabID: UUID, source: NSView, pasteboard: NSPasteboard,
      zermReadAloud: ZermReadAloudService = .live
    ) {
      self.init(
        engine: engine, tabID: tabID, source: source, pasteboard: pasteboard,
        readAloud: zermReadAloud)
    }

    init?(
      session: PrivatePageSession, tabID: UUID, source: NSView,
      pasteboard: NSPasteboard = .general,
      zermReadAloud: ZermReadAloudService = .live
    ) {
      self.init(
        session: session, tabID: tabID, source: source, pasteboard: pasteboard,
        readAloud: zermReadAloud)
    }
  #else
    init?(engine: BrowserEngine, tabID: UUID, source: NSView, pasteboard: NSPasteboard) {
      self.init(
        engine: engine, tabID: tabID, source: source, pasteboard: pasteboard, readAloud: ())
    }

    init?(
      session: PrivatePageSession, tabID: UUID, source: NSView,
      pasteboard: NSPasteboard = .general
    ) {
      self.init(
        session: session, tabID: tabID, source: source, pasteboard: pasteboard, readAloud: ())
    }
  #endif

  private init?(
    engine: BrowserEngine, tabID: UUID, source: NSView, pasteboard: NSPasteboard,
    readAloud: ReadAloudDependency
  ) {
    guard let store = engine.store, !engine.isClosed, !engine.runtime.isQuitting,
      engine.liveTabs.contains(tabID),
      engine.runtime.windowID(forTabID: tabID.uuidString) == engine.windowID,
      engine.runtime.profileID(forTabID: tabID.uuidString)
        == store.session.selectedSpace.profileID.uuidString,
      engine.runtime.view(forTabID: tabID.uuidString) === source
    else { return nil }
    Self.focusSplitPane(tabID, in: store)
    guard let target = engine.siteControlTarget, target.tabID == tabID,
      NavigationInput.isWebURL(target.url)
    else { return nil }
    self.target = target
    self.source = source
    connection = InspectorConnection(engine: engine)
    self.store = store
    self.pasteboard = pasteboard
    self.zermReadAloud = readAloud
    let documentID = engine.pages[tabID]?.documentID
    currentTarget = { [weak engine] in
      guard let engine, engine.pages[tabID]?.documentID == documentID else { return nil }
      return engine.siteControlTarget
    }
  }

  private init?(
    session: PrivatePageSession, tabID: UUID, source: NSView, pasteboard: NSPasteboard,
    readAloud: ReadAloudDependency
  ) {
    guard let store = session.store, !session.runtime.isQuitting,
      session.ownsLiveTab(tabID, profileID: store.session.selectedSpace.profileID),
      session.runtime.view(
        forPrivateTabID: tabID.uuidString, windowID: session.windowID, contextID: session.contextID
      ) === source
    else { return nil }
    Self.focusSplitPane(tabID, in: store)
    guard let target = session.inspectorTarget, target.tabID == tabID,
      NavigationInput.isWebURL(target.url)
    else { return nil }
    self.target = target
    self.source = source
    connection = InspectorConnection(session: session)
    self.store = store
    self.pasteboard = pasteboard
    self.zermReadAloud = readAloud
    let documentID = session.pages[tabID]?.documentID
    currentTarget = { [weak session] in
      guard let session, session.pages[tabID]?.documentID == documentID else { return nil }
      return session.inspectorTarget
    }
  }

  /// The split background's event monitor can miss clicks inside the embedded renderer.
  /// Select only a verified member of the visible split, before inspecting the click.
  private static func focusSplitPane(_ tabID: UUID, in store: BrowserStore) {
    guard store.sheet == nil, !store.commandIsOpen,
      store.session.selectedPage?.tab.id != tabID,
      store.selectedSplit?.tabIDs.contains(tabID) == true
    else { return }
    store.focusSplitTab(tabID)
  }

  private var ownsCurrentPage: Bool {
    guard let source, !connection.runtime.isQuitting else { return false }
    guard currentTarget() == target, store?.sheet == nil, store?.commandIsOpen == false,
      store?.session.selectedSpace.profileID == target.profileID
    else { return false }
    let id = target.tabID.uuidString
    if let contextID = connection.contextID {
      return connection.runtime.view(
        forPrivateTabID: id, windowID: connection.windowID, contextID: contextID
      ) === source
    }
    return connection.runtime.profileID(forTabID: id) == target.profileID.uuidString
      && connection.runtime.view(forTabID: id) === source
  }

  var isCurrent: Bool { ownsCurrentPage && connection.isReady(for: target) }

  /// Enqueue before the AppKit monitor returns the original mouse event to the renderer.
  func watchClick() {
    guard isCurrent else { return }
    let script = PageContextHit.watchClick(id: clickID)
    if let contextID = connection.contextID {
      connection.runtime.evaluate(
        inPrivateTabID: target.tabID.uuidString, windowID: connection.windowID,
        contextID: contextID, script: script
      ) { _ in }
    } else {
      connection.runtime.evaluate(inTabID: target.tabID.uuidString, script: script) { _ in }
    }
  }

  /// Suppress the fallback if ownership changed or the site opened its own menu.
  func populate(_ menu: NSMenu, x: Double, y: Double) async -> Bool {
    guard ownsCurrentPage else { return false }
    guard connection.isReady(for: target) else { return true }
    let lookup = await PageContextLookup.limited { await inspect(x: x, y: y) }
    guard !Task.isCancelled, isCurrent else { return false }
    switch lookup {
    case .siteMenu: return false
    case .page: return true
    case .hit(let hit):
      append(hit, to: menu)
      return true
    }
  }

  func append(_ hit: PageContextHit, to menu: NSMenu, nativeSource: (() -> Bool)? = nil) {
    guard isCurrent, hit.page == target.url, nativeSource?() != false else { return }
    let copyPageURL: @MainActor () -> Void = { _ = store?.copyURL(target.url, to: pasteboard) }
    let readAloud: (@MainActor (String) -> Void)?
    #if !SHAAR_APPSTORE
      let isPrivate = connection.contextID != nil || store?.isPrivate == true
      if !isPrivate, hit.selection != nil, zermReadAloud.isAvailable {
        let service = zermReadAloud
        let weakStore = store
        readAloud = { [weak weakStore] text in
          Task { @MainActor in
            let succeeded = await service.readAloud(text)
            if !succeeded {
              weakStore?.showToast(ShellL10n.string("Could not read aloud with Zerm"))
            }
          }
        }
      } else {
        readAloud = nil
      }
    #else
      readAloud = nil
    #endif
    hit.appendItems(
      to: menu, pasteboard: pasteboard, nativeCopyPageURL: nativeSource == nil ? nil : copyPageURL,
      readAloud: readAloud,
      isCurrent: { isCurrent && nativeSource?() != false },
      open: { store?.perform(.open($0)) },
      export: { url, action in
        let count = action == .copy ? pasteboard.changeCount : nil
        Task { await exportImage(url, action: action, clipboardCount: count) }
      })
  }

  private func inspect(x: Double, y: Double) async -> PageContextLookup {
    let reply = try? await connection.call(
      "Runtime.evaluate",
      params: [
        "expression": PageContextHit.script(x: x, y: y, id: clickID), "returnByValue": true,
        "silent": true, "timeout": 120,
      ], target: target)
    guard !Task.isCancelled, let result = reply?["result"] as? [String: Any],
      let value = result["value"] as? [String: Any]
    else { return .page }
    if value["siteMenu"] as? Bool == true { return .siteMenu }
    guard let hit = PageContextHit(value: value, page: target.url) else { return .page }
    return .hit(hit)
  }

  func exportImage(
    _ url: URL, action: PageContextImage.Action, clipboardCount: Int?
  ) async {
    guard isCurrent else { return }
    do {
      _ = try await connection.call("Page.enable", params: [:], target: target)
      guard isCurrent else { return }
      let tree = try await connection.call("Page.getResourceTree", params: [:], target: target)
      guard isCurrent,
        let frameID = PageContextImage.frameID(in: tree, page: target.url, image: url)
      else { throw CocoaError(.fileReadUnknown) }
      let response = try await connection.call(
        "Page.getResourceContent",
        params: ["url": url.absoluteString, "frameId": frameID], target: target)
      guard isCurrent, response["base64Encoded"] as? Bool == true,
        let encoded = response["content"] as? String,
        let file = await PageContextImage.decode(encoded), isCurrent
      else { throw CocoaError(.fileReadCorruptFile) }
      switch action {
      case .copy:
        guard let clipboardCount, file.copy(to: pasteboard, ifUnchangedSince: clipboardCount)
        else { throw CocoaError(.fileWriteUnknown) }
      case .download:
        let profile = target.profileID
        guard
          let directory = store?.preferences.downloadDirectory(for: profile)
            ?? connection.runtime.downloadsDirectory(forProfileID: profile.uuidString)
        else { throw CocoaError(.fileNoSuchFile) }
        _ = try await file.save(in: directory, source: url)
        if isCurrent { store?.showToast(ShellL10n.string("Image downloaded")) }
      }
    } catch {
      guard isCurrent else { return }
      store?.showToast(
        action == .copy
          ? ShellL10n.string("Could not copy image")
          : ShellL10n.string("Could not download image"))
    }
  }
}
