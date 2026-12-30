// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// Arc-style address shown centered in the page card's top bar.
struct PageAddressField: View {
  @Bindable var store: BrowserStore
  var tabID: UUID? = nil
  @AppStorage(DevelopmentModePreference.key) private var developmentModeEnabled = true
  @Environment(\.layoutDirection) private var layoutDirection
  @State private var pasteboardChangeCount = NSPasteboard.general.changeCount
  @State private var shareAnchor = WebShareAnchor()

  static func displayAddress(for url: URL?) -> String? {
    if let website = url.flatMap(NavigationInput.websiteOfSourcePage) {
      return displayAddress(for: website).map { "view-source:\($0)" }
    }
    if let url, NavigationInput.isLocalFileURL(url) {
      let name = url.lastPathComponent
      return name.isEmpty || name == "/" ? nil : name
    }
    guard let url, let host = url.host(), !host.isEmpty else { return nil }
    return displayHost(host, port: url.port)
  }

  static func displayHost(_ host: String, port: Int?) -> String {
    let shownHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    return port.map { "\(shownHost):\($0)" } ?? shownHost
  }

  static func accessibilityLabel(for url: URL?) -> String {
    guard let url else { return CommandPanel.searchPrompt }
    let shown =
      NavigationInput.isLocalFileURL(url)
      ? (displayAddress(for: url) ?? url.lastPathComponent)
      : url.absoluteString
    let address = ShellL10n.format(
      "Current address: %@. Search or enter address",
      arguments: [.string(shown)])
    return "\(CommandPanel.localizedDisplayName). \(address)"
  }

  private func displayAddress(for url: URL?) -> String {
    if developmentModeEnabled, let url, DevelopmentPage.detect(url: url).isDevelopmentPage {
      return url.absoluteString
    }
    return Self.displayAddress(for: url) ?? CommandPanel.searchPrompt
  }

  var body: some View {
    let tab =
      if let tabID {
        store.session.page(forTabID: tabID)?.tab
      } else {
        store.session.selectedPage?.tab
      }
    let url = tab.flatMap { store.isStartPage($0.id, url: $0.url) ? nil : $0.url }
    Button {
      if let tabID { store.focusSplitTab(tabID) }
      store.showAddressEditor(tabID: tabID)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: url == nil ? "magnifyingglass" : "link")
        Text(displayAddress(for: url))
          .environment(
            \.layoutDirection,
            url == nil || url.map(NavigationInput.isLocalFileURL) == true
              ? layoutDirection : .leftToRight
          )
          .lineLimit(1)
          .truncationMode(.middle)
      }
      .font(.system(size: 13))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 10)
      .frame(height: 26)
      .contentShape(Rectangle())
    }
    .accessibilityLabel(Self.accessibilityLabel(for: url))
    .browserChromeControl("browser.chrome.address")
    .background { WebShareAnchorView(anchor: shareAnchor).allowsHitTesting(false) }
    .help(
      url.map {
        NavigationInput.isLocalFileURL($0)
          ? (Self.displayAddress(for: $0) ?? CommandPanel.searchPrompt)
          : $0.absoluteString
      } ?? CommandPanel.searchPrompt
    )
    .onHover { hovering in
      if hovering { pasteboardChangeCount = NSPasteboard.general.changeCount }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    {
      _ in
      pasteboardChangeCount = NSPasteboard.general.changeCount
    }
    .contextMenu {
      let _ = pasteboardChangeCount
      Button(ShellL10n.string("Copy URL"), icon: .copyURL) {
        if let url { _ = store.copyURL(url) }
      }
      .disabled(!BrowserStore.canCopyURL(url))
      Button(ShellL10n.string("Share Page…"), icon: .share) {
        store.sharePage(tabID: tabID, from: shareAnchor)
      }
      .disabled(store.pageShare(tabID: tabID) == nil)
      Button(ShellL10n.string("Paste and Go"), icon: .pasteAndGo) {
        _ = Self.pasteAndGo(in: store, tabID: tabID)
      }
      .disabled(!Self.canPasteAndGo(in: store, tabID: tabID))
    }
  }

  private static func allowsPaste(in store: BrowserStore, tabID: UUID?) -> Bool {
    guard store.sheet == nil, !store.commandIsOpen else { return false }
    guard let tabID else { return true }
    return store.selectedSplit?.tabIDs.contains(tabID) == true
  }

  static func canPasteAndGo(
    in store: BrowserStore, tabID: UUID? = nil,
    pasteboard: any PasteAndGoPasteboard = NSPasteboard.general
  ) -> Bool {
    guard allowsPaste(in: store, tabID: tabID) else { return false }
    let searchEngine = store.preferences.searchEngine(for: store.session.selectedSpace.profileID)
    return PasteAndGoCommand.destination(in: pasteboard, searchEngine: searchEngine) != nil
  }

  @discardableResult
  static func pasteAndGo(
    in store: BrowserStore, tabID: UUID? = nil,
    pasteboard: any PasteAndGoPasteboard = NSPasteboard.general,
    navigate: ((URL) -> Bool)? = nil
  ) -> Bool {
    guard allowsPaste(in: store, tabID: tabID) else { return false }
    let searchEngine = store.preferences.searchEngine(for: store.session.selectedSpace.profileID)
    return PasteAndGoCommand.route(in: pasteboard, store: store, searchEngine: searchEngine) {
      url in
      if let tabID {
        store.focusSplitTab(tabID)
        guard store.session.selectedPage?.tab.id == tabID else { return false }
      }
      if let navigate { return navigate(url) }
      if let privatePage = store.privatePage {
        return privatePage.navigateCurrentPage(to: url)
      }
      if let engine = store.engine {
        return engine.navigateCurrentPage(to: url)
      }
      store.perform(.open(url))
      return true
    }
  }
}
