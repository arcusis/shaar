// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// What the browser has, before anything is added: which kinds of things, and from which Spaces.
struct BrowserImportFound: View {
  let model: BrowserImportModel
  @Environment(\.importText) private var text

  var body: some View {
    Form {
      if !contents.isEmpty {
        Section(text.string("What to import")) {
          ForEach(contents, id: \.self, content: toggle)
        }
      }
      Section {
        ForEach(model.places) { BrowserImportPlaceRow(model: model, place: $0) }
      } header: {
        Text(text.string(model.areProfiles ? "Profiles" : "Spaces"))
      } footer: {
        notes
      }
    }
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
    .padding(.horizontal, OnboardingMetrics.margin - 20)
  }

  /// Only what the chosen Spaces have, so that no switch is without effect.
  private var contents: [BrowserImportModel.Content] {
    BrowserImportModel.Content.allCases.filter { model.amount(of: $0) > 0 }
  }

  private func toggle(_ content: BrowserImportModel.Content) -> some View {
    Toggle(
      text.amount(model.amount(of: content), of: content),
      isOn: Binding(
        get: { model.contents.contains(content) }, set: { model.take(content, $0) })
    )
    .accessibilityIdentifier("import.content.\(content)")
  }

  private var notes: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(remarks, id: \.self) {
        BrowserImportNote(text: $0, symbol: "exclamationmark.triangle")
      }
      Text(text.nothingChanges(in: model.source))
      Text(text.string("Passwords are not copied. You will sign in to your websites again."))
    }
    .font(.callout)
    .foregroundStyle(.secondary)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var remarks: [String] {
    model.warnings.map(text.warning)
      + [
        model.places.contains { $0.libraryOnly != nil }
          ? text.string(
            "Use Choose Items to add bookmarks or history to an existing profile without copying its Space."
          ) : nil,
        model.locksTabs ? text.locksTabs(model.source) : nil, text.leftOut(model.notes),
      ].compactMap(\.self)
  }
}

/// A Space, or a profile that becomes one, with a switch and with its tabs one click away.
private struct BrowserImportPlaceRow: View {
  let model: BrowserImportModel
  let place: BrowserImportModel.Place
  @State private var showsItems = false
  @Environment(\.importText) private var text

  var body: some View {
    HStack(spacing: 12) {
      if let library = place.libraryOnly {
        label
        Spacer(minLength: 8)
        Button(text.string("Choose Items")) { showsItems = true }
          .popover(isPresented: $showsItems) { choices(library) }
      } else {
        Toggle(
          isOn: Binding(
            get: { place.isChosen },
            set: { isChosen in model.updatePlace(place.id) { $0.isChosen = isChosen } })
        ) { label }
        .toggleStyle(.checkbox)
        .accessibilityIdentifier("import.place.\(place.id)")
        Spacer(minLength: 8)
        if place.isChosen {
          if !model.areProfiles { target }
          if place.hasEntries { items }
        }
      }
    }
  }

  private var label: some View {
    HStack(spacing: 10) {
      BrowserImportSpaceBadge(space: place.preview)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: place.preview.name).lineLimit(1)
        if let caption { Text(caption).font(.callout).foregroundStyle(.secondary) }
      }
    }
  }

  private func choices(_ library: BrowserImportModel.Library) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(verbatim: place.preview.name).font(.headline)
      Text(
        text.string(
          "Choose bookmarks or history to add to this profile. Its Space and tabs stay as they are."
        ))
      if library.bookmarks > 0 { choice(.bookmarks, count: library.bookmarks) }
      if library.historyPages > 0 { choice(.history, count: library.historyPages) }
    }
    .padding(16)
    .frame(width: 340)
    .shellLocalization()
  }

  private func choice(_ content: BrowserImportModel.Content, count: Int) -> some View {
    Toggle(
      text.amount(count, of: content),
      isOn: Binding(
        get: { place.libraryOnly?.selection.contains(content) == true },
        set: { take in
          model.updatePlace(place.id) {
            if take {
              $0.libraryOnly?.selection.insert(content)
            } else {
              $0.libraryOnly?.selection.remove(content)
            }
          }
        })
    )
  }

  private var caption: String? {
    if place.isKnown { return text.string("In Shaar") }
    let tabs = place.preview.tabs.count
    return tabs > 0 ? text.pinnedTabs(tabs) : nil
  }

  private var target: some View {
    Picker(
      text.string("Profile in Shaar"),
      selection: Binding(
        get: { model.targets[place.profileID] },
        set: { target in if let target { model.setTarget(target, for: place) } })
    ) {
      ForEach(model.targetChoices(for: place), id: \.self) { target in
        Text(verbatim: text.target(target, among: model.profiles)).tag(Optional(target))
      }
    }
    .labelsHidden()
    .pickerStyle(.menu)
    .fixedSize()
    .help(text.string("Profile in Shaar"))
  }

  private var items: some View {
    Button(text.string("Choose Items")) { showsItems = true }
      .popover(isPresented: $showsItems) {
        BrowserImportItemList(model: model, place: place)
          .environment(\.importText, text)
          .shellLocalization()
      }
  }
}

/// The symbol of the Space on its color.
private struct BrowserImportSpaceBadge: View {
  let space: BrowserSpace
  @ScaledMetric private var size: CGFloat = 26

  var body: some View {
    SymbolImage(symbol: space.symbol)
      .font(.callout.weight(.semibold))
      .foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(space.themeColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .accessibilityHidden(true)
  }
}

/// The pinned tabs and folders of one Space. A folder that stays takes everything in it along.
struct BrowserImportItemList: View {
  let model: BrowserImportModel
  let place: BrowserImportModel.Place
  @Environment(\.importText) private var text

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: place.preview.name)
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
        .padding([.horizontal, .top], 16)
        .padding(.bottom, 8)
      List(place.preview.pinnedItems(includingCollapsed: true), rowContent: row)
        .listStyle(.inset)
    }
    .frame(width: 340, height: 360)
  }

  @ViewBuilder private func row(_ item: PinnedSidebarItem) -> some View {
    switch item {
    case .tab(let tab, let depth):
      entry(tab.id, parent: tab.folderID, depth: depth) {
        Label {
          Text(verbatim: tab.displayName).lineLimit(1)
        } icon: {
          Image(systemName: "globe").foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .help(Text(verbatim: tab.url.absoluteString))
      }
    case .folder(let folder, let depth):
      HStack {
        entry(folder.id, parent: folder.parentID, depth: depth) {
          Label {
            Text(verbatim: folder.name).lineLimit(1)
          } icon: {
            Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
          }
        }
        Spacer(minLength: 8)
        Text(verbatim: String(place.tabCounts[folder.id] ?? 0)).foregroundStyle(.secondary)
      }
    }
  }

  private func entry(
    _ id: UUID, parent: UUID?, depth: Int, @ViewBuilder label: () -> some View
  ) -> some View {
    let parentIsOut = place.isLeftOut(folder: parent)
    return Toggle(
      isOn: Binding(
        get: { !place.leftOut.contains(id) && !parentIsOut },
        set: { _ in model.toggleEntry(id, in: place.id) }),
      label: label
    )
    .toggleStyle(.checkbox)
    .disabled(parentIsOut)
    .padding(.leading, CGFloat(depth) * 16)
  }
}
