// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import Observation
  import SwiftUI

  @MainActor @Observable
  final class SettingsShaarCommandModel {
    enum Copied { case searchPathLine, setup }

    private(set) var state = ShaarCommandInstaller.State.notInstalled
    private(set) var canInstall = false
    private(set) var canRemove = false
    /// Set if an administrator has to remove one of our links.
    private(set) var administratorText: String?
    private(set) var changeFailed = false
    private(set) var copied: Copied?

    private let installer: ShaarCommandInstaller
    private let copy: @MainActor (String) -> Void

    init(
      installer: ShaarCommandInstaller = ShaarCommandInstaller(),
      copy: @escaping @MainActor (String) -> Void = SettingsShaarCommandModel.copyToPasteboard
    ) {
      self.installer = installer
      self.copy = copy
      refresh()
    }

    /// Only looks. Settings calls this when the page opens.
    func refresh() {
      state = installer.state()
      canInstall = installer.canInstall
      canRemove = installer.canRemove
      administratorText = installer.linkOfAdministrator.map {
        SettingsL10n.format(
          "Only an administrator of this Mac can change or remove the command here: %@",
          .string(ShaarCommandInstaller.shown($0)))
      }
    }

    var canCopySetup: Bool { state != .toolMissing && state != .moveNeeded }

    var needsSearchPathLine: Bool {
      guard case .installed(let path) = state else { return false }
      return path.hasSuffix("/.local/bin/\(ShaarCommandInstaller.name)")
    }

    func install() { change(installer.install) }
    func remove() { change(installer.remove) }

    private func change(_ body: () throws -> Void) {
      do {
        try body()
        changeFailed = false
      } catch ShaarCommandInstaller.Failure.needsAdministrator {
        // The page says it as long as the link is there.
        changeFailed = false
      } catch {
        changeFailed = true
      }
      copied = nil
      refresh()
    }

    func copySearchPathLine() {
      copy(ShaarCommandInstaller.searchPathLine)
      copied = .searchPathLine
    }

    func copySetup() {
      guard canCopySetup, let setup = try? installer.setupForAIApps() else { return }
      copy(setup)
      copied = .setup
    }

    static func copyToPasteboard(_ text: String) {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    }
  }

  /// Settings → AI Agents: the command for a terminal and the setup for AI apps.
  struct SettingsShaarCommandSection: View {
    let model: SettingsShaarCommandModel

    var body: some View {
      Section {
        LabeledContent(SettingsL10n.string("The shaar command")) {
          VStack(alignment: .trailing, spacing: 2) {
            Text(model.state.title)
            if let path = model.state.path { pathText(path) }
          }
        }
        if let explanation = model.state.explanation { SettingsAIAgentsWarning(text: explanation) }
        if let text = model.administratorText { SettingsAIAgentsWarning(text: text) }
        buttons
        if model.needsSearchPathLine { searchPathHint }
        LabeledContent(SettingsL10n.string("Setup for AI apps (MCP)")) {
          copyButton(.setup, action: model.copySetup).disabled(!model.canCopySetup)
        }
      } header: {
        Text(SettingsL10n.string("Connect an agent"))
      } footer: {
        Text(Self.footer)
      }
      .onAppear { model.refresh() }
    }

    static var footer: String {
      SettingsL10n.string(
        "An agent uses the shaar command in a terminal, or the setup that you paste into its settings. It can do nothing without your permission."
      )
    }

    private var buttons: some View {
      HStack(spacing: 10) {
        Button(SettingsL10n.string("Install Command")) { model.install() }
          .disabled(!model.canInstall)
          .accessibilityIdentifier("settings.aiAgents.command.install")
        Button(SettingsL10n.string("Remove Command")) { model.remove() }
          .disabled(!model.canRemove)
          .accessibilityIdentifier("settings.aiAgents.command.remove")
        if model.changeFailed {
          Text(SettingsL10n.string("This did not work. Try again.")).foregroundStyle(.red)
        }
      }
    }

    private var searchPathHint: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(
          SettingsL10n.string(
            "If your terminal does not find the command, add this line to the settings of your shell:"
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        HStack {
          pathText(ShaarCommandInstaller.searchPathLine)
          Spacer(minLength: 0)
          copyButton(.searchPathLine, action: model.copySearchPathLine)
        }
      }
    }

    private func copyButton(
      _ item: SettingsShaarCommandModel.Copied, action: @escaping () -> Void
    ) -> some View {
      Button(SettingsL10n.string(model.copied == item ? "Copied" : "Copy"), action: action)
    }

    private func pathText(_ path: String) -> some View {
      Text(verbatim: path)
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
        .environment(\.layoutDirection, .leftToRight)
    }
  }

  struct SettingsAIAgentsWarning: View {
    let text: String

    var body: some View {
      Label {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
      }
      .font(.caption)
    }
  }

  extension ShaarCommandInstaller {
    /// Whoever made a link chose its text. It must stay one line and cannot turn the direction.
    static func shown(_ path: String) -> String {
      String(
        String.UnicodeScalarView(
          path.unicodeScalars.filter {
            ![.control, .format, .lineSeparator, .paragraphSeparator]
              .contains($0.properties.generalCategory)
          }))
    }
  }

  extension ShaarCommandInstaller.State {
    var title: String {
      switch self {
      case .toolMissing, .moveNeeded: SettingsL10n.string("Not available")
      case .notInstalled: SettingsL10n.string("Not installed")
      case .installed: SettingsL10n.string("Installed")
      case .otherCopy: SettingsL10n.string("Belongs to another copy of Shaar")
      case .taken: SettingsL10n.string("Name already in use")
      }
    }

    var path: String? {
      switch self {
      case .installed(let path), .taken(let path): ShaarCommandInstaller.shown(path)
      case .otherCopy(_, let tool): ShaarCommandInstaller.shown(tool)
      case .toolMissing, .moveNeeded, .notInstalled: nil
      }
    }

    var explanation: String? {
      switch self {
      case .toolMissing:
        SettingsL10n.string("This copy of Shaar does not contain the command.")
      case .moveNeeded:
        SettingsL10n.string(
          "Move Shaar to your Applications folder and open it from there. Then you can install the command."
        )
      case .taken:
        SettingsL10n.string(
          "Another program already uses the name shaar. Shaar does not change it. Remove or rename it if you want this command."
        )
      case .notInstalled, .installed, .otherCopy: nil
      }
    }
  }
#endif
