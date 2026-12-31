// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The filters, the search and the menu.
struct HistoryTopRow: View {
  @Bindable var model: HistoryPageModel
  let layout: HistoryPageLayout
  let profiles: [BrowserProfile]
  let spaces: [BrowserSpace]
  let colors: HistoryColors
  let isSearchFocused: FocusState<Bool>.Binding
  let actions: HistoryPageActions

  var body: some View {
    if layout.isNarrowest {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          searchField
          moreMenu
        }
        filters
      }
    } else {
      HStack(spacing: 8) {
        filters
        if layout.isWide { Spacer(minLength: 0) }
        searchField.frame(width: layout.isWide ? 300 : nil)
        moreMenu
      }
    }
  }

  private var filters: some View {
    HStack(spacing: 6) {
      Menu {
        ForEach(profiles) { profile in
          choice(profile.name, isChosen: profile.id == model.filter.profileID) {
            model.show(profileID: profile.id)
          }
        }
      } label: {
        pill(profileName, isSet: false) {
          Image(systemName: "person.fill")
            .font(.system(size: 7.5, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 15, height: 15)
            .background(colors.tint, in: Circle())
            .padding(.leading, -3)
        }
        .spoken(as: PanelsL10n.string("Profile") + ", " + profileName)
      }
      .accessibilityIdentifier("history.profile")
      Menu {
        choice(PanelsL10n.string("All Spaces"), isChosen: model.filter.spaceID == nil) {
          model.show(spaceID: nil)
        }
        Divider()
        ForEach(profileSpaces) { space in
          choice(space.name, isChosen: space.id == model.filter.spaceID) {
            model.show(spaceID: space.id)
          }
        }
      } label: {
        pill(spaceName, isSet: model.filter.spaceID != nil)
          .spoken(as: PanelsL10n.string("Space") + ", " + spaceName)
      }
      .accessibilityIdentifier("history.space")
      Menu {
        choice(PanelsL10n.string("All Websites"), isChosen: model.filter.website == nil) {
          model.show(website: nil)
        }
        Divider()
        ForEach(model.websites.prefix(25), id: \.self) { website in
          choice(website, isChosen: website == model.filter.website) {
            model.show(website: website)
          }
        }
      } label: {
        pill(websiteName, isSet: model.filter.website != nil)
          .spoken(as: PanelsL10n.string("Website") + ", " + websiteName)
      }
      .accessibilityIdentifier("history.website")
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.plain)
    .fixedSize()
  }

  private var profileName: String {
    profiles.first { $0.id == model.filter.profileID }?.name ?? ""
  }
  private var profileSpaces: [BrowserSpace] {
    spaces.filter { $0.profileID == model.filter.profileID }
  }
  private var spaceName: String {
    spaces.first { $0.id == model.filter.spaceID }?.name ?? PanelsL10n.string("All Spaces")
  }
  private var websiteName: String { model.filter.website ?? PanelsL10n.string("All Websites") }

  private func choice(
    _ name: String, isChosen: Bool, action: @escaping () -> Void
  ) -> some View {
    Toggle(name, isOn: Binding(get: { isChosen }, set: { _ in action() }))
  }

  private func pill(
    _ name: String, isSet: Bool, @ViewBuilder badge: () -> some View = { EmptyView() }
  ) -> some View {
    HStack(spacing: 6) {
      badge()
      Text(name).lineLimit(1).truncationMode(.tail).frame(maxWidth: 160)
        .fixedSize()
      Image(systemName: "chevron.up.chevron.down")
        .font(.system(size: 8, weight: .medium))
        .foregroundStyle(colors.tertiary)
    }
    .font(.system(size: 12.5, weight: .medium))
    .foregroundStyle(colors.text)
    .padding(.leading, 12)
    .padding(.trailing, 9)
    .frame(height: 30)
    .background(isSet ? colors.selection : colors.control, in: Capsule())
    .contentShape(Capsule())
  }

  private var searchField: some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass").font(.system(size: 12))
        .foregroundStyle(colors.secondary)
        .accessibilityHidden(true)
      TextField(
        "", text: Binding(get: { model.filter.search }, set: { model.search($0) })
      )
      .textFieldStyle(.plain)
      .font(.system(size: 13))
      .focused(isSearchFocused)
      .background(alignment: .leading) {
        // AppKit draws its own hint in its own colour, and in Hebrew at the wrong side.
        if model.filter.search.isEmpty {
          Text(PanelsL10n.string("Search History"))
            .font(.system(size: 13))
            .foregroundStyle(colors.secondary)
            .accessibilityHidden(true)
        }
      }
      .accessibilityLabel(PanelsL10n.string("Search History"))
      .accessibilityIdentifier("history.search")
      if model.filter.search.isEmpty {
        Text(verbatim: "⌘F").font(.system(size: 11, weight: .medium))
          .environment(\.layoutDirection, .leftToRight)
          .foregroundStyle(colors.tertiary)
          .accessibilityHidden(true)
      } else {
        Button {
          model.search("")
        } label: {
          Image(systemName: "xmark.circle.fill").font(.system(size: 14))
            .foregroundStyle(colors.tertiary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(PanelsL10n.string("Clear Search"))
      }
    }
    .padding(.horizontal, 11)
    .frame(height: 30)
    .background(isSearchFocused.wrappedValue ? colors.card : colors.control, in: Capsule())
    .overlay {
      if isSearchFocused.wrappedValue {
        Capsule()
          .inset(by: -1.25)
          .stroke(colors.tint.opacity(0.6), lineWidth: 2.5)
          .allowsHitTesting(false)
      }
    }
  }

  private var moreMenu: some View {
    Menu {
      Button(
        PanelsL10n.string("Clear History…"), icon: .delete, action: actions.clearHistory)
      if let website = model.filter.website ?? model.selectedPage?.website {
        Button(PanelsL10n.format("Delete All from %@…", .string(website)), icon: .delete) {
          actions.askToDeleteWebsite(website)
        }
      }
      Divider()
      Button(
        PanelsL10n.string("Choose How Long History Is Kept…"), icon: .history,
        action: actions.showSettings)
      Button(
        PanelsL10n.string("Import from Another Browser…"), icon: .importData,
        action: actions.importHistory)
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(colors.text)
        .frame(width: 30, height: 30)
        .background(colors.control, in: Circle())
        .contentShape(Circle())
        .spoken(as: PanelsL10n.string("More"))
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.plain)
    .fixedSize()
    .accessibilityIdentifier("history.more")
  }
}
