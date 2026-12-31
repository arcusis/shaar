// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Quartz
import SwiftUI

/// Renders a local file inside a normal browser tab using the same Quick Look (`autostarts = false`)
/// and shared fallback message/banner views as the Library File Viewer Pane.
struct NativeFileTabView: View {
  @Bindable var page: NativeFilePage

  var body: some View {
    VStack(spacing: 0) {
      FileViewerBanners(
        resolution: page.state.resolution,
        showQuickLookFindNotice: page.showQuickLookFindNotice,
        isQuickLook: isQuickLook,
        onOpenInDefaultApp: { page.openInDefaultApp() },
        onDismissFindNotice: { page.showQuickLookFindNotice = false }
      )
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(Color(nsColor: .textBackgroundColor))
    .onKeyPress(characters: CharacterSet(charactersIn: "fF"), phases: .down) { press in
      guard press.modifiers == .command else { return .ignored }
      return page.handleFindShortcut() ? .handled : .ignored
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(PanelsL10n.string("File viewer"))
  }

  private var isQuickLook: Bool {
    if case .quickLook = page.state { return true }
    return false
  }

  @ViewBuilder
  private var content: some View {
    switch page.state {
    case .closed:
      Color.clear

    case .loading:
      VStack {
        ProgressView()
          .controlSize(.regular)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

    case .quickLook(let resolution):
      FileViewerQuickLookView(url: resolution.url, reloadToken: page.reloadToken)
        .id("\(resolution.url.absoluteString)#\(page.reloadToken)")

    case .message(let resolution):
      FileViewerMessageView(
        resolution: resolution,
        surface: .tab,
        maxDescriptionWidth: 360,
        onOpenInDefaultApp: { page.openInDefaultApp() },
        onShowInFinder: { page.showInFinder() }
      )
    }
  }
}
