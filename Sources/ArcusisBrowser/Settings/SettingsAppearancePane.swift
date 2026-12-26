// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct SettingsAppearancePane: View {
  let state: BrowserSettingsState
  @AppStorage("settingsAppearance") private var savedTheme = SettingsTheme.system.rawValue

  private var theme: SettingsTheme { SettingsTheme(rawValue: savedTheme) ?? .system }

  var body: some View {
    SettingsPage(section: .appearance) {
      Section {
        HStack(spacing: 16) {
          ForEach(SettingsTheme.allCases) { choice in
            ThemeCard(theme: choice, isChosen: choice == theme) { savedTheme = choice.rawValue }
          }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SettingsL10n.string("Theme"))
        .settingsRow(.theme)
      } header: {
        Text(SettingsL10n.string("Theme"))
      } footer: {
        Text(SettingsL10n.string("System follows your Mac appearance."))
      }
      Section {
        Toggle(
          SettingsL10n.string("Show sidebar in new windows"),
          isOn: Binding(
            get: { state.sidebarInitiallyVisible }, set: { state.setSidebarInitiallyVisible($0) })
        )
        .accessibilityIdentifier("settings.sidebarInNewWindows")
        .settingsRow(.sidebar)
      } header: {
        Text(SettingsL10n.string("Sidebar"))
      } footer: {
        Text(SettingsL10n.string("Windows that are open now stay as they are."))
      }
    }
    .onChange(of: savedTheme) { _, value in BrowserSettingsAppearance.apply(value) }
  }
}

/// The raw values are saved.
enum SettingsTheme: String, CaseIterable, Identifiable {
  case system, light, dark

  var id: Self { self }

  var title: String {
    switch self {
    case .system: SettingsL10n.string("System")
    case .light: SettingsL10n.string("Light")
    case .dark: SettingsL10n.string("Dark")
    }
  }
}

/// A small window in the colors of the theme.
private struct ThemeCard: View {
  let theme: SettingsTheme
  let isChosen: Bool
  let choose: () -> Void

  var body: some View {
    Button(action: choose) {
      VStack(spacing: 8) {
        picture
          .frame(width: 132, height: 84)
          .clipShape(.rect(cornerRadius: 10, style: .continuous))
          .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .strokeBorder(.separator)
          }
          .padding(4)
          .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
              .strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 3)
          }
        HStack(spacing: 5) {
          if isChosen {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(Color.accentColor)
              .accessibilityHidden(true)
          }
          Text(theme.title).fontWeight(isChosen ? .semibold : .regular)
        }
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(theme.title)
    .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default, choose)
    .accessibilityIdentifier("settings.theme.\(theme.rawValue)")
  }

  @ViewBuilder
  private var picture: some View {
    switch theme {
    case .light: ThemePicture().environment(\.colorScheme, .light)
    case .dark: ThemePicture().environment(\.colorScheme, .dark)
    case .system:
      ThemePicture().environment(\.colorScheme, .light)
        .overlay {
          ThemePicture().environment(\.colorScheme, .dark)
            .mask(alignment: .trailing) {
              GeometryReader { place in
                Rectangle()
                  .frame(width: place.size.width / 2)
                  .frame(maxWidth: .infinity, alignment: .trailing)
              }
            }
        }
    }
  }
}

private struct ThemePicture: View {
  var body: some View {
    HStack(spacing: 6) {
      VStack(alignment: .leading, spacing: 5) {
        ForEach(0..<4, id: \.self) { row in
          Capsule()
            .fill(row == 1 ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
            .frame(width: row.isMultiple(of: 2) ? 24 : 30, height: 5)
        }
        Spacer(minLength: 0)
      }
      .padding(.top, 14)
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .topLeading) {
          VStack(alignment: .leading, spacing: 5) {
            Capsule().fill(.secondary).frame(width: 40, height: 5)
            Capsule().fill(.quaternary).frame(width: 58, height: 4)
            Capsule().fill(.quaternary).frame(width: 50, height: 4)
          }
          .padding(9)
        }
    }
    .padding(7)
    .background(Color(nsColor: .windowBackgroundColor))
    .accessibilityHidden(true)
  }
}
