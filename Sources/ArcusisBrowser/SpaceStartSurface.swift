// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// A Space without a page: its name, a way to go somewhere, and in a new browser what to do first.
struct SpaceStartSurface: View {
  let store: BrowserStore

  var body: some View {
    let space = store.session.selectedSpace
    VStack(spacing: 20) {
      SymbolImage(symbol: space.symbol)
        .font(.largeTitle)
        .foregroundStyle(space.themeColor)
        .accessibilityHidden(true)
      VStack(spacing: 6) {
        Text(space.name)
          .font(.title.weight(.semibold))
          .accessibilityAddTraits(.isHeader)
        Text(ShellL10n.format("%@ profile", arguments: [.string(store.profileName)]))
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      if store.session.selectedPage == nil {
        search
        if store.isNewBrowser { firstSteps }
      } else {
        ShellL10n.text("Browsing is not available in this development preview.")
          .foregroundStyle(.secondary)
      }
    }
    .multilineTextAlignment(.center)
    .padding(32)
  }

  private var search: some View {
    Button {
      store.showCommand()
    } label: {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
        Text(CommandPanel.searchPrompt)
        Spacer(minLength: 32)
        ShellL10n.text("⌘T")
          .foregroundStyle(.secondary)
          .environment(\.layoutDirection, .leftToRight)
          .accessibilityHidden(true)
      }
    }
    .buttonStyle(OnboardingRowButtonStyle())
    .frame(maxWidth: 440)
    .accessibilityIdentifier("start.search")
  }

  private var firstSteps: some View {
    HStack(spacing: 12) {
      if store.importActions != nil {
        Button {
          store.showBrowserImport()
        } label: {
          Label(
            ShellL10n.string("Import from Another Browser…"), systemImage: "square.and.arrow.down")
        }
        .accessibilityIdentifier("start.import")
      }
      Button {
        store.spaceEditor = .create
      } label: {
        Label(ShellL10n.string("New space…"), systemImage: "plus.square.on.square")
      }
      .accessibilityIdentifier("start.newSpace")
    }
    .controlSize(.large)
  }
}

extension BrowserStore {
  /// Nothing was opened, saved or imported yet, in any Space.
  var isNewBrowser: Bool {
    session.favorites.isEmpty && session.closedTabs.isEmpty
      && session.spaces.allSatisfy { $0.tabs.isEmpty && $0.folders.isEmpty }
  }
}
