// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// Four steps from the first start to the first page. Every one of them can be skipped.
struct FirstRunSetupView: View {
  static let size = NSSize(width: 720, height: 520)

  let model: FirstRunSetupModel

  var body: some View {
    OnboardingFrame(
      step: model.step,
      progress: OnboardingProgress(number: model.stepNumber, count: model.steps.count)
    ) {
      content
    } leading: {
      if !model.isLastStep { skipButton }
    } trailing: {
      buttons
    }
    .frame(width: Self.size.width, height: Self.size.height)
  }

  @ViewBuilder private var content: some View {
    switch model.step {
    case .welcome: FirstRunWelcome(location: model.location)
    case .importData:
      if let browserImport = model.browserImport { BrowserImportFlowView(model: browserImport) }
    case .profile: FirstRunProfile(model: model)
    case .power: FirstRunPower()
    }
  }

  @ViewBuilder private var skipButton: some View {
    let button = Button(SettingsL10n.string("Skip Setup"), action: model.finish)
      .buttonStyle(.borderless)
    if model.step == .welcome { button.keyboardShortcut(.cancelAction) } else { button }
  }

  @ViewBuilder private var buttons: some View {
    if model.step == .importData, let browserImport = model.browserImport {
      BrowserImportButtons(
        model: browserImport,
        skip: .init(title: SettingsL10n.string("Not Now"), action: model.advance),
        finish: .init(title: SettingsL10n.string("Continue"), action: model.advance),
        leave: model.goBack)
    } else {
      if model.step != .welcome {
        Button(SettingsL10n.string("Back"), action: model.goBack).keyboardShortcut(.cancelAction)
      }
      Button(primaryTitle, action: model.advance)
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("firstRun.main")
    }
  }

  private var primaryTitle: String {
    switch model.step {
    case .welcome: SettingsL10n.string("Get Started")
    case .power: SettingsL10n.string("Start Browsing")
    case .importData, .profile: SettingsL10n.string("Continue")
    }
  }
}

/// The gateway, the name and one sentence. From a disk image also how to install Shaar.
private struct FirstRunWelcome: View {
  let location: FirstRunLocation
  @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 32

  private static let icon: NSImage = {
    let bundled = Bundle.main.url(forResource: "Shaar", withExtension: "icns")
    let preview = URL(filePath: "Resources/Branding/Shaar.icns")
    return NSImage(contentsOf: bundled ?? preview) ?? NSImage()
  }()

  var body: some View {
    VStack(spacing: 24) {
      Image(nsImage: Self.icon)
        .resizable()
        .interpolation(.high)
        .frame(width: 128, height: 128)
        .accessibilityHidden(true)
      OnboardingHeading(
        title: SettingsL10n.format("Welcome to %@", .string(FirstRunBrand.name)),
        message: SettingsL10n.string("A calm place for your tabs, bookmarks, and Spaces."),
        alignment: .center, font: BrandFont.font(size: titleSize, weight: 600))
      if location.needsInstallation { installation }
    }
    .padding(.horizontal, OnboardingMetrics.margin)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var installation: some View {
    OnboardingCard {
      VStack(alignment: .leading, spacing: 10) {
        Text(SettingsL10n.format("Finish installing %@", .string(FirstRunBrand.name)))
          .font(.headline)
        Text(
          SettingsL10n.format(
            "Drag %@ to Applications, then open it there. Your setup will resume on the next launch.",
            .string(FirstRunBrand.name))
        )
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        Button(SettingsL10n.string("Show Applications Folder")) {
          NSWorkspace.shared.open(URL(filePath: "/Applications", directoryHint: .isDirectory))
        }
      }
    }
    .frame(maxWidth: 480)
  }
}
