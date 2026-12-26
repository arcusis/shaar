// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The first profile, the look of Shaar, and whether links from other apps open here.
struct FirstRunProfile: View {
  @Bindable var model: FirstRunSetupModel
  @AppStorage("settingsAppearance") private var appearance = "system"

  var body: some View {
    VStack(spacing: 0) {
      OnboardingHeading(
        title: SettingsL10n.string("Make it yours"),
        message: SettingsL10n.string(
          "A profile keeps its own sign-ins, cookies, history and extensions.")
      )
      .padding(.horizontal, OnboardingMetrics.margin)
      Form {
        Section(SettingsL10n.string("Your first profile")) {
          ProfileIdentityFields(
            name: $model.identity.name, symbol: $model.identity.symbol,
            color: $model.identity.color, nameIdentifier: "firstRun.profileName")
        }
        Section {
          Picker(SettingsL10n.string("Appearance"), selection: $appearance) {
            Text(SettingsL10n.string("System")).tag("system")
            Text(SettingsL10n.string("Light")).tag("light")
            Text(SettingsL10n.string("Dark")).tag("dark")
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("firstRun.appearance")
          defaultBrowser
        }
      }
      .formStyle(.grouped)
      .scrollContentBackground(.hidden)
      .padding(.horizontal, OnboardingMetrics.margin - 20)
    }
    .onChange(of: appearance) { _, value in BrowserSettingsAppearance.apply(value) }
    .onAppear(perform: model.refreshDefaultBrowser)
  }

  private var defaultBrowser: some View {
    LabeledContent {
      if model.isDefaultBrowser {
        Label(FirstRunSetupModel.isDefaultBrowser, systemImage: "checkmark.circle.fill")
          .foregroundStyle(.secondary)
      } else {
        Button(SettingsL10n.string("Set as Default Browser")) {
          Task { await model.becomeDefaultBrowser() }
        }
        .disabled(model.location.needsInstallation)
        .accessibilityIdentifier("firstRun.defaultBrowser")
      }
    } label: {
      Text(SettingsL10n.string("Default browser"))
      Text(model.defaultBrowserFailure ?? defaultBrowserHint)
        .foregroundStyle(
          model.defaultBrowserFailure == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
    }
  }

  private var defaultBrowserHint: String {
    SettingsL10n.format(
      model.location.needsInstallation
        ? "Move %@ to Applications before setting it as your default browser."
        : "Links from other apps then open in %@.", .string(FirstRunBrand.name))
  }
}

/// The name, the color and the icon of a profile, as rows of a form. Setup and New Profile share it.
struct ProfileIdentityFields: View {
  @Binding var name: String
  @Binding var symbol: String
  @Binding var color: ProfileColorChoice
  let nameIdentifier: String
  /// Whether a profile may go without a color.
  var offersNoColor = false
  @State private var choosesSymbol = false
  @ScaledMetric private var badgeSize: CGFloat = 40

  var body: some View {
    HStack(spacing: 12) {
      ProfileBadge(color: color.rgb, symbol: symbol, size: badgeSize).accessibilityHidden(true)
      TextField(SettingsL10n.string("Profile name"), text: $name)
        .textFieldStyle(.roundedBorder)
        .labelsHidden()
        .controlSize(.large)
        .accessibilityLabel(SettingsL10n.string("Profile name"))
        .accessibilityIdentifier(nameIdentifier)
    }
    LabeledContent(SettingsL10n.string("Color")) {
      SetupColorSwatches(color: $color, offersNoColor: offersNoColor)
    }
    LabeledContent(SettingsL10n.string("Icon")) {
      Button {
        choosesSymbol = true
      } label: {
        SymbolImage(symbol: symbol).frame(minWidth: 24)
      }
      .accessibilityLabel(SettingsL10n.string("Change Profile Icon"))
      .accessibilityIdentifier("profile.icon")
      .popover(isPresented: $choosesSymbol) {
        SymbolPicker(symbol: $symbol).settingsLocalization()
      }
    }
  }
}

/// The named colors in one row. A color of one's own is in Settings.
struct SetupColorSwatches: View {
  @Binding var color: ProfileColorChoice
  var offersNoColor = false

  var body: some View {
    HStack(spacing: 2) {
      if offersNoColor {
        swatch(SettingsL10n.string("No color"), .none) {
          Image(systemName: "circle.slash").resizable().foregroundStyle(.secondary)
        }
      }
      ForEach(SpaceTint.allCases, id: \.self) { tint in
        swatch(
          SettingsL10n.string(tint.rawValue.capitalized), ProfileColorChoice(tint: tint),
          rgb: SpaceTintRGB.color(for: tint))
      }
      ForEach(ThemeColorPalette.extras, id: \.name) { extra in
        swatch(extra.name, ProfileColorChoice(customRGB: extra.color), rgb: extra.color)
      }
    }
  }

  private func swatch(_ name: String, _ choice: ProfileColorChoice, rgb: SpaceRGBColor) -> some View
  {
    swatch(SettingsL10n.format("%@ color", .string(name)), choice) {
      Circle().fill(Color(spaceRGB: rgb))
    }
  }

  private func swatch(
    _ name: String, _ choice: ProfileColorChoice, @ViewBuilder mark: () -> some View
  ) -> some View {
    let isSelected = color.rgb == choice.rgb
    return Button {
      color = choice
    } label: {
      mark()
        .frame(width: 18, height: 18)
        .padding(4)
        .overlay(Circle().strokeBorder(isSelected ? Color.primary : .clear, lineWidth: 2))
        .contentShape([.interaction, .focusEffect], Circle())
    }
    .buttonStyle(.plain)
    .help(name)
    .accessibilityLabel(name)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}
