// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

extension BrowserStore {
  /// Reading the other browser again needs an explicit choice, including after a restart.
  func offerHistoryImportRecovery(in window: NSWindow) {
    guard !isPrivate, let importActions else { return }
    let text = BrowserImportText()
    let alert = NSAlert()
    alert.messageText = text.string("History import was interrupted.")
    alert.informativeText = text.string(
      "Choose the same browser and profile, then select history in Choose Items. Shaar skips visits you already have."
    )
    alert.addButton(withTitle: text.string("Import from Another Browser…"))
    alert.addButton(withTitle: text.string("Cancel")).keyEquivalent = "\u{1b}"
    alert.beginSheetModal(for: window) { [weak self] response in
      importActions.workspace.acknowledgeInterruptedImport()
      if response == .alertFirstButtonReturn { self?.showBrowserImport() }
    }
  }
}

/// The import over a browser window: File > Import from Another Browser, the Library, and History.
struct BrowserImportSheet: View {
  static let size = CGSize(width: 580, height: 540)

  let model: BrowserImportModel
  let close: () -> Void
  @Environment(\.importText) private var text

  var body: some View {
    VStack(spacing: 0) {
      BrowserImportFlowView(model: model).padding(.top, 28)
      Divider()
      HStack(spacing: 12) {
        if !hasArrived {
          Button(text.string("Cancel"), role: .cancel, action: close)
            .keyboardShortcut(.cancelAction)
        }
        Spacer(minLength: 12)
        BrowserImportButtons(
          model: model, finish: .init(title: text.string("Done"), action: close))
      }
      .controlSize(.large)
      .padding(.horizontal, OnboardingMetrics.footerMargin)
      .padding(.vertical, 16)
    }
    .frame(width: Self.size.width, height: Self.size.height)
    .onExitCommand(perform: close)
  }

  private var hasArrived: Bool {
    if case .arrived = model.step { true } else { false }
  }
}

/// The buttons of the step that is on the screen. The main one answers Return.
struct BrowserImportButtons: View {
  struct Exit {
    let title: String
    let action: () -> Void
  }

  let model: BrowserImportModel
  /// Leaves without an import, from the list of browsers. Nil where Cancel does that.
  var skip: Exit?
  let finish: Exit
  /// From the list of browsers to what came before it. Escape then goes back too.
  var leave: (() -> Void)?
  @Environment(\.importText) private var text

  var body: some View {
    if let back { backButton(back) }
    switch model.step {
    case .start: if let skip { main(skip.title, action: skip.action) }
    case .permission: main(text.string("Choose the folder…"), action: chooseFile)
    case .reading: EmptyView()
    case .found:
      main(
        model.failure == .importing
          ? text.string("Try Again") : text.importButton(model.counts),
        action: model.bringOver
      )
      .disabled(model.counts.isEmpty)
    case .arrived(let receipt):
      if !receipt.isEmpty || model.isDelivering || (model.delivery?.bookmarks ?? 0) > 0 {
        undoButton
      }
      main(finish.title, action: finish.action)
    case .missing: main(text.string("Choose a File…"), action: chooseFile)
    case .refused: refused
    }
  }

  private var back: (() -> Void)? {
    switch model.step {
    case .start: leave
    case .arrived: nil
    default: model.goBack
    }
  }

  @ViewBuilder private func backButton(_ action: @escaping () -> Void) -> some View {
    let button = Button(text.string("Back"), action: action)
      .accessibilityIdentifier("import.back")
    if leave == nil { button } else { button.keyboardShortcut(.cancelAction) }
  }

  private func main(_ title: String, action: @escaping () -> Void) -> some View {
    Button(title, action: action)
      .buttonStyle(.borderedProminent)
      .keyboardShortcut(.defaultAction)
      .accessibilityIdentifier("import.main")
  }

  /// macOS lists what it refused in System Settings. For Safari its own export needs less.
  @ViewBuilder private var refused: some View {
    if model.source == .safari {
      main(text.string("Choose a File…"), action: chooseFile)
    } else {
      Button(text.string("Try Again")) { Task { await model.tryAgain() } }
      main(text.string("Open Settings"), action: model.openSystemSettings)
    }
  }

  /// Undo can also stop a delivery in progress.
  private var undoButton: some View {
    Button(text.string("Undo Import")) { Task { await model.undo() } }
      .disabled(model.isWorking)
      .accessibilityIdentifier("import.undo")
  }

  private func chooseFile() { model.isChoosingFile = true }
}
