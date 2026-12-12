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
  @State private var pasteboardChangeCount = NSPasteboard.general.changeCount

  static func displayAddress(for url: URL?) -> String? {
    guard let url, let host = url.host(), !host.isEmpty else { return nil }
    let shownHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    return url.port.map { "\(shownHost):\($0)" } ?? shownHost
  }

  static func accessibilityLabel(for url: URL?) -> String {
    guard let url else { return CommandPanel.searchPrompt }
    let address = ShellL10n.format(
      "Current address: %@. Search or enter address",
      arguments: [.string(url.absoluteString)])
    return "\(CommandPanel.localizedDisplayName). \(address)"
  }

  private func displayAddress(for url: URL?) -> String {
    if developmentModeEnabled, let url, DevelopmentPage.detect(url: url).isDevelopmentPage {
      return url.absoluteString
    }
    return Self.displayAddress(for: url) ?? CommandPanel.searchPrompt
  }

  var body: some View {
    let url =
      tabID.flatMap { id in store.session.page(forTabID: id)?.tab.url }
      ?? store.session.selectedPage?.tab.url
    Button {
      if let tabID { store.focusSplitTab(tabID) }
      store.showAddressEditor(tabID: tabID)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: url == nil ? "magnifyingglass" : "link")
        Text(displayAddress(for: url))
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
    .help(url?.absoluteString ?? CommandPanel.searchPrompt)
    .onHover { hovering in
      if hovering { pasteboardChangeCount = NSPasteboard.general.changeCount }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
      _ in
      pasteboardChangeCount = NSPasteboard.general.changeCount
    }
    .contextMenu {
      let _ = pasteboardChangeCount
      Button(ShellL10n.string("Copy URL")) {
        if let url { _ = store.copyURL(url) }
      }
      .disabled(!BrowserStore.canCopyURL(url))
      Button(ShellL10n.string("Paste and Go")) {
        _ = Self.pasteAndGo(in: store, tabID: tabID)
      }
      .disabled(!Self.canPasteAndGo(in: store))
    }
  }

  static func canPasteAndGo(
    in store: BrowserStore, pasteboard: any PasteAndGoPasteboard = NSPasteboard.general
  ) -> Bool {
    let searchEngine = store.preferences.searchEngine(for: store.session.selectedSpace.profileID)
    return PasteAndGoCommand.destination(in: pasteboard, searchEngine: searchEngine) != nil
  }

  @discardableResult
  static func pasteAndGo(
    in store: BrowserStore, tabID: UUID? = nil,
    pasteboard: any PasteAndGoPasteboard = NSPasteboard.general,
    navigate: ((URL) -> Bool)? = nil
  ) -> Bool {
    if let tabID { store.focusSplitTab(tabID) }
    let searchEngine = store.preferences.searchEngine(for: store.session.selectedSpace.profileID)
    let performNavigate: (URL) -> Bool =
      navigate ?? { url in
        if let privatePage = store.privatePage {
          return privatePage.navigateCurrentPage(to: url)
        }
        if let engine = store.engine {
          return engine.navigateCurrentPage(to: url)
        }
        store.perform(.open(url))
        return true
      }
    return PasteAndGoCommand.route(
      in: pasteboard, store: store, searchEngine: searchEngine, navigate: performNavigate)
  }
}
