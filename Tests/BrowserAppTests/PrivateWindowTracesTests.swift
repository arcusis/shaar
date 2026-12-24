// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import BrowserCore
  import ChromiumBridge
  import Testing

  @testable import ArcusisBrowser

  /// Everything the app saves beside a private window with many tabs, searched for its pages.
  @Suite @MainActor
  struct PrivateWindowTracesTests {
    private static let shown = "shown.example"
    private static let hidden = "hidden.example"

    @Test func noFileKnowsThePagesOfAPrivateWindow() async throws {
      let folder = FileManager.default.temporaryDirectory.appending(path: "traces-\(UUID())")
      defer { try? FileManager.default.removeItem(at: folder) }
      let file = WorkspaceFile(
        url: folder.appending(path: "workspace.json"),
        legacySessionURL: folder.appending(path: "session.json"))
      let icons = FaviconCache(directory: folder.appending(path: "icons"))
      let archive = ClosedTabArchive(url: folder.appending(path: "closed-tabs.sqlite"))
      let workspace = try BrowserWorkspaceStore(
        file: file, faviconCache: icons, closedTabArchive: archive)
      let runtime = AgentTabsRuntime()
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
        presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { runtime.keyWindow })
      host.webKitStores = { WebKitStores { _ in .nonPersistent() } }
      defer {
        host.detach()
        for window in runtime.windows.values { window.close() }
      }
      try host.restore()
      let ordinary = try #require(host.contexts.values.first).store
      host.perform(.newPrivateWindow)
      let owner = try #require(host.privateWindowOwners.first)

      // The same is done in both windows, so the search proves itself with the ordinary one.
      let identities = try [(ordinary, Self.shown), (owner.store, Self.hidden)].map {
        try browse(in: $0, on: $1)
      }
      runtime.onPrivateWindowClosed?(owner.contextID, owner.windowID)
      #expect(host.privateWindowOwners.isEmpty)
      ordinary.nativeTabClosed(try #require(ordinary.session.selectedPage).tab.id)
      file.saveRollingBackupNow(workspace.workspace)
      #expect(workspace.persistSnapshot() && workspace.persistSnapshot())
      _ = try await archive.tabs()  // The archive writes in the background.

      let found = try files(in: folder, with: Self.shown)
      #expect(
        found.isSuperset(of: ["workspace.json", "workspace.json.backup", "closed-tabs.sqlite"]))
      #expect(found.contains { $0.hasPrefix("workspace-backups/") })
      #expect(found.contains { $0.hasPrefix("icons/") })
      #expect(try files(in: folder, with: identities[0].uuidString).isEmpty == false)
      #expect(try files(in: folder, with: Self.hidden) == [])
      #expect(try files(in: folder, with: identities[1].uuidString) == [])
    }

    /// Opens, changes, pins, files away and closes tabs. Returns a tab that stays.
    private func browse(in store: BrowserStore, on site: String) throws -> UUID {
      for number in 0..<200 { store.perform(.open(URL(string: "https://\(site)/\(number)")!)) }
      let tabs = store.session.selectedSpace.tabs.filter { $0.url.host == site }.map(\.id)
      #expect(tabs.count == 200)
      for tab in tabs {
        let address = URL(string: "https://\(site)/later")!
        store.nativeTabChanged(tab, url: address, title: "Title at \(site)")
      }
      if store.keepsPages { store.togglePin(tabs[0]) }
      let space = store.session.selectedSpaceID
      let folder = store.createFolder(name: "Folder of \(site)", in: space)
      #expect(store.moveTab(tabs[1], from: space, to: space, folderID: try #require(folder)))
      #expect(store.addCurrentPageAsFavorite() == store.keepsPages)
      for tab in tabs[2..<4] {
        store.rememberFavicon(
          NSImage(size: NSSize(width: 16, height: 16)), forTab: tab, host: site)
      }
      store.rememberFavicon(FaviconFixture.icon(.blue), forTab: tabs[2], host: site)
      for tab in tabs[4..<8] { store.nativeTabClosed(tab) }
      return tabs[2]
    }

    /// The names of all files that hold the text, hidden ones too.
    private func files(in folder: URL, with text: String) throws -> Set<String> {
      let names = try #require(FileManager.default.enumerator(atPath: folder.path))
      return Set(
        try names.compactMap { $0 as? String }.filter { name in
          let url = folder.appending(path: name)
          guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            return false
          }
          return try name.contains(text)
            || Data(contentsOf: url).range(of: Data(text.utf8)) != nil
        })
    }
  }
#endif
