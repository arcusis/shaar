// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct SettingsAboutPane: View {
  let state: BrowserSettingsState
  @State private var copiedDiagnostics = false

  /// The slogan starts with a Hebrew word, which would turn the English sentence around.
  private static var directionMark: String {
    BrowserLanguage.currentLaunchLanguage.isRightToLeft ? "\u{200F}" : "\u{200E}"
  }

  private var facts: SettingsDiagnostics {
    SettingsDiagnostics(engineVersion: state.runtime?.chromiumVersion)
  }

  var body: some View {
    SettingsPage(section: .about) {
      Section { hero }
      Section {
        LabeledContent(SettingsL10n.string("Version"), value: facts.version)
          .settingsRow(.version)
        LabeledContent(SettingsL10n.string("Build"), value: facts.build)
        if let engine = facts.engineVersion {
          LabeledContent(SettingsL10n.string("Shaar engine"), value: engine)
        }
      }
      Section {
        LabeledContent {
          Button(
            SettingsL10n.string(copiedDiagnostics ? "Copied" : "Copy Diagnostics"),
            action: copyDiagnostics
          )
          .accessibilityIdentifier("settings.about.copyDiagnostics")
        } label: {
          Text(SettingsL10n.string("Diagnostics"))
          Text(
            SettingsL10n.string(
              "Versions of Shaar, its engine and macOS, for a report. Nothing about you or your pages."
            ))
        }
        .settingsRow(.diagnostics)
        #if !SHAAR_APPSTORE
          if let updater = state.updater(), updater.isAvailable {
            LabeledContent(SettingsL10n.string("Software updates")) {
              Button(SettingsL10n.string("Check for Updates…")) { updater.checkForUpdates() }
            }
          }
        #endif
      }
    }
  }

  private var hero: some View {
    VStack(spacing: 10) {
      Image(nsImage: SettingsAppIcon.image)
        .resizable()
        .interpolation(.high)
        .frame(width: 96, height: 96)
        .accessibilityHidden(true)
      Text(verbatim: ProductIdentity.name)
        .font(.largeTitle.weight(.semibold))
        .accessibilityAddTraits(.isHeader)
      Text(verbatim: Self.directionMark + ProductIdentity.meaning).foregroundStyle(.secondary)
      Text(
        SettingsL10n.string(
          "Copyright © 2026 Arcusis LTD. The source code is licensed under MPL-2.0.")
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 12)
  }

  private func copyDiagnostics() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(facts.report, forType: .string)
    copiedDiagnostics = true
    AccessibilityNotification.Announcement(SettingsL10n.string("Copied")).post()
  }
}

/// What a report about a problem needs. It is always in English and names no person, page or file.
struct SettingsDiagnostics: Equatable {
  let version: String
  let build: String
  let engineVersion: String?
  let system: String

  init(
    info: [String: Any] = Bundle.main.infoDictionary ?? [:], engineVersion: String?,
    system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
  ) {
    let unknown = SettingsL10n.string("Unknown")
    version = info["CFBundleShortVersionString"] as? String ?? unknown
    build = info["CFBundleVersion"] as? String ?? unknown
    self.engineVersion = engineVersion
    self.system = [system.majorVersion, system.minorVersion, system.patchVersion]
      .map(String.init).joined(separator: ".")
  }

  var report: String {
    [
      "\(ProductIdentity.name) \(version) (\(build)), \(DistributionChannel.current.rawValue)",
      engineVersion.map { "Chromium \($0)" },
      "macOS \(system)",
      "Language: \(BrowserLanguage.currentLaunchLanguage.localeIdentifier)",
    ].compactMap(\.self).joined(separator: "\n")
  }
}

@MainActor
private enum SettingsAppIcon {
  /// A preview or a test runs outside the app, and the file is in the repository there.
  static let image: NSImage = {
    let file =
      Bundle.main.url(forResource: "Shaar", withExtension: "icns")
      ?? URL(filePath: "Resources/Branding/Shaar.icns")
    return NSImage(contentsOf: file) ?? NSApplication.shared.applicationIconImage
  }()
}
