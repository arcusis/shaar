// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI
import UniformTypeIdentifiers

/// The import, step by step, without its buttons: setup and the import sheet put those into their
/// own footer with `BrowserImportButtons`.
struct BrowserImportFlowView: View {
  @Bindable var model: BrowserImportModel
  @Environment(\.importText) private var text
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(spacing: 0) {
      OnboardingHeading(
        title: text.title(
          model.step, source: model.source, newPlaces: newPlaces, failure: model.failure,
          areProfiles: model.areProfiles),
        message: text.sentence(for: model)
      )
      .padding(.horizontal, OnboardingMetrics.margin)
      details.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.step)
    .fileImporter(
      isPresented: $model.isChoosingFile,
      allowedContentTypes: [.folder, .json, .text, .html, .propertyList]
    ) { result in
      guard case .success(let url) = result else { return }
      Task { await model.readChosen(url) }
    }
    .fileDialogDefaultDirectory(model.source.panelFolder)
    .fileDialogConfirmationLabel(Text(text.string("Import")))
    .confirmationDialog(
      text.string("Undo the import?"), isPresented: $model.asksBeforeUndo
    ) {
      Button(text.string("Undo Import"), role: .destructive) {
        Task { await model.undoWithoutAsking() }
      }
      // In Hebrew "Cancel" and "Undo" begin with the same word, so this button says what stays.
      Button(text.string("Keep Imported Data"), role: .cancel) {}
        .keyboardShortcut(.cancelAction)
    } message: {
      if case .arrived(let receipt) = model.step {
        Text(
          text.undoQuestion(
            kept: model.keptHistory, wasUsed: model.wasUsed, libraryOnly: receipt.isEmpty))
      }
    }
  }

  private var newPlaces: Int? {
    model.isSecondImport ? model.places.filter { !$0.isKnown }.count : nil
  }

  @ViewBuilder private var details: some View {
    switch model.step {
    case .start:
      BrowserImportSourceList(model: model)
    case .reading:
      ProgressView().controlSize(.small).padding(.top, 48)
    case .found:
      BrowserImportFound(model: model)
    case .arrived(let receipt):
      BrowserImportArrived(model: model, receipt: receipt)
    case .permission, .missing, .refused:
      BrowserImportOtherWay(model: model)
    }
  }
}

/// The browsers to choose from. Those on this Mac come first, with their own icon.
private struct BrowserImportSourceList: View {
  let model: BrowserImportModel
  @Environment(\.importText) private var text

  var body: some View {
    ScrollView {
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12
      ) {
        ForEach(model.sources, content: row)
      }
      .padding(.horizontal, OnboardingMetrics.margin)
      .padding(.vertical, 24)
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private func row(_ source: BrowserImportSource) -> some View {
    let isAbsent = model.absentSources.contains(source)
    return Button {
      Task { await model.choose(source) }
    } label: {
      HStack(spacing: 12) {
        BrowserImportSourceIcon(source: source)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: source.title).font(.headline)
          Text(text.brings(source, isAbsent: isAbsent)).font(.callout).foregroundStyle(.secondary)
        }
        Spacer(minLength: 8)
        Image(systemName: "chevron.forward")
          .font(.callout.weight(.semibold))
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
    }
    .buttonStyle(OnboardingRowButtonStyle())
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("import.source.\(source.rawValue)")
  }
}

/// The icon of the app, or a plain one on a Mac without it.
struct BrowserImportSourceIcon: View {
  let source: BrowserImportSource
  @ScaledMetric private var size: CGFloat = 32

  var body: some View {
    Group {
      if let icon = source.icon {
        Image(nsImage: icon).resizable()
      } else {
        Image(systemName: "globe").resizable().fontWeight(.light).foregroundStyle(.secondary)
          .padding(4)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

/// What to do when Shaar has to be shown the data: what else can be chosen.
private struct BrowserImportOtherWay: View {
  let model: BrowserImportModel
  @Environment(\.importText) private var text
  @State private var isTargeted = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: OnboardingMetrics.cardRadius, style: .continuous)
    VStack(spacing: 12) {
      BrowserImportSourceIcon(source: model.source)
      Text(text.string("You can also drop the file or folder here."))
      if let hint { Text(hint) }
      if case .refused(isLastWay: false) = model.step, model.source != .safari {
        Button(text.string("Choose the folder…")) { model.isChoosingFile = true }
      }
    }
    .font(.callout)
    .foregroundStyle(.secondary)
    .multilineTextAlignment(.center)
    .padding(24)
    .frame(maxWidth: .infinity, minHeight: 160)
    .background(Color.accentColor.opacity(isTargeted ? 0.12 : 0), in: shape)
    .overlay {
      shape.strokeBorder(
        isTargeted ? Color.accentColor : Color(nsColor: .separatorColor),
        style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
    }
    .contentShape(shape)
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first else { return false }
      Task { await model.readChosen(url) }
      return true
    } isTargeted: {
      isTargeted = $0
    }
    .padding(.horizontal, OnboardingMetrics.margin)
    .padding(.vertical, 24)
  }

  private var hint: String? {
    if case .missing = model.step { text.profileFolderWorks(model.source) } else { nil }
  }
}

/// The result: what is still on its way, what did not go as expected, and where to find the rest.
private struct BrowserImportArrived: View {
  let model: BrowserImportModel
  let receipt: SidebarImportReceipt
  @Environment(\.importText) private var text

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if model.isDelivering {
          HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(
              text.string(
                model.isWorking ? "Stopping the import…" : "Adding your bookmarks and history…"))
          }
          .foregroundStyle(.secondary)
        } else if let failed = model.delivery.flatMap(text.failed) {
          OnboardingCard {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
              BrowserImportNote(text: failed, symbol: "exclamationmark.triangle")
              Spacer(minLength: 12)
              Button(text.string("Try Again"), action: model.deliverWhatIsMissing)
            }
          }
        }
        ForEach(remarks, id: \.self) { BrowserImportNote(text: $0, symbol: "info.circle") }
        BrowserImportNote(text: whereToLook, symbol: "sidebar.leading")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, OnboardingMetrics.margin)
      .padding(.vertical, 24)
    }
    .scrollBounceBehavior(.basedOnSize)
    .disabled(model.isWorking)
  }

  private var remarks: [String] {
    [
      model.storageNotice, model.delivery.flatMap { text.withoutRoom($0, from: model.source) },
      text.roomForFavorites(receipt),
    ].compactMap(\.self)
  }

  private var whereToLook: String {
    text.string(
      receipt.spaces.isEmpty
        ? "Bookmarks and history are in the Library, at the bottom of the sidebar."
        : "A tab loads its page when you click it.")
  }
}

/// One remark with a symbol in front of it.
struct BrowserImportNote: View {
  let text: String
  let symbol: String

  var body: some View {
    Label {
      Text(text).fixedSize(horizontal: false, vertical: true)
    } icon: {
      Image(systemName: symbol).accessibilityHidden(true)
    }
    .font(.callout)
    .foregroundStyle(.secondary)
  }
}
