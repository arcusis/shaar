// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// A Space of the other browser as the sidebar of Shaar will show it: Favorites, tabs, folders.
/// While the person chooses, a click leaves a tab or a folder out.
struct ImportGateSidebar: View {
  let model: ImportGateModel
  let place: ImportGateModel.Place
  let isCompact: Bool
  /// How many stones have arrived in the foot. Nil before the walk: then all are there.
  var landed: Int?
  @State private var opened: Set<UUID> = []
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.gateText) private var text

  private var isChoosing: Bool { model.step == .choosing }

  var body: some View {
    let space = place.preview
    VStack(spacing: 0) {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ImportGateFavorites(tabs: model.frontFavorites, color: place.stoneColor)
          name(of: space)
          ForEach(items) { row($0) }
          if let library = place.library {
            ImportGateLibraryRows(library: library, limit: folderLimit)
          }
        }
        .padding(.horizontal, isCompact ? 6 : 10).padding(.top, isCompact ? 8 : 10)
        .padding(.bottom, 14)
      }
      .scrollIndicators(.never).scrollDisabled(!isChoosing)
      .mask {
        LinearGradient(
          stops: [.init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
          startPoint: .top, endPoint: .bottom)
      }
      ImportGateSidebarFoot(places: model.places, front: place, landed: landed)
        .frame(height: isCompact ? 30 : 40).padding(.horizontal, isCompact ? 6 : 10)
    }
    .font(.system(size: 13))
    .background(SpaceChromeTint(space: space).color(for: colorScheme))
    .id(place.id)
    .transition(.opacity)
    .animation(.smooth(duration: 0.24), value: place.id)
  }

  /// As tall as its contents, up to the height of the opening.
  static func height(of place: ImportGateModel.Place, favorites: Int, isCompact: Bool) -> Double {
    guard !isCompact else { return 362 }
    let top = place.preview.tabs.filter { $0.folderID == nil }.count
    let folders = place.preview.folders.filter { $0.parentID == nil }.count
    let library = place.library.map { 70 + 27 * min($0.folders.count, 2) } ?? 0
    let content = 96 + (favorites + 3) / 4 * 43 + (top + folders) * 30 + library
    return Double(min(362, max(232, content)))
  }

  /// How many folders of the bookmarks show below the tabs. More of them while choosing.
  private var folderLimit: Int { isChoosing ? 20 : max(2, 6 - items.count) }

  /// Folders are closed until the person opens them.
  private var items: [PinnedSidebarItem] {
    guard !place.libraryOnly else { return [] }
    var space = place.preview
    space.folders = space.folders.map {
      var folder = $0
      folder.isCollapsed = !opened.contains(folder.id)
      return folder
    }
    return space.pinnedItems(includingCollapsed: false)
  }

  private func name(of space: BrowserSpace) -> some View {
    HStack(spacing: isCompact ? 4 : 7) {
      SymbolImage(symbol: space.symbol).frame(width: 16)
      Text(verbatim: space.name).fontWeight(.semibold).lineLimit(1)
      Spacer(minLength: 2)
      if let status = text.status(place) { Text(status).foregroundStyle(.secondary).fixedSize() }
    }
    .padding(.horizontal, isCompact ? 2 : 5).frame(height: isCompact ? 28 : 34).padding(.top, 4)
    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
  }

  @ViewBuilder private func row(_ item: PinnedSidebarItem) -> some View {
    switch item {
    case .tab(let tab, let depth):
      entry(tab.id, title: tab.displayName, parent: tab.folderID, depth: depth) {
        ImportGateLetter(title: tab.displayName, color: place.stoneColor, size: 16)
      }
    case .folder(let folder, let depth):
      HStack(spacing: 3) {
        chevron(folder)
        entry(
          folder.id, title: folder.name, parent: folder.parentID, depth: 0,
          details: String(place.tabCounts[folder.id] ?? 0)
        ) {
          Image(systemName: "folder").frame(width: 16)
        }
      }
      .padding(.leading, CGFloat(depth) * 14)
    }
  }

  private func chevron(_ folder: BrowserFolder) -> some View {
    let isOpen = opened.contains(folder.id)
    return Button {
      opened.formSymmetricDifference([folder.id])
    } label: {
      Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold))
        .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 12, height: rowHeight)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).foregroundStyle(.secondary).disabled(!isChoosing)
    .accessibilityLabel(text.fold(folder.name, isOpen: isOpen))
  }

  private var rowHeight: CGFloat { isCompact ? 25 : 30 }

  @ViewBuilder private func entry<Lead: View>(
    _ id: UUID, title: String, parent: UUID?, depth: Int, details: String? = nil,
    @ViewBuilder lead: () -> Lead
  ) -> some View {
    let parentIsOut = isLeftOut(folder: parent)
    let label = HStack(spacing: isCompact ? 6 : 8) {
      lead().accessibilityHidden(true)
      Text(verbatim: title).lineLimit(1)
      Spacer(minLength: 2)
      if let details { Text(verbatim: details).foregroundStyle(.secondary) }
    }
    if isChoosing {
      Toggle(
        isOn: Binding(
          get: { !place.leftOut.contains(id) && !parentIsOut },
          set: { _ in model.toggleEntry(id) })
      ) { label }
      .toggleStyle(ImportGateEntryStyle(height: rowHeight, indent: CGFloat(depth) * 14))
      .disabled(parentIsOut)
    } else {
      label.padding(.horizontal, isCompact ? 4 : 7).frame(height: rowHeight)
        .accessibilityElement(children: .combine)
    }
  }

  private func isLeftOut(folder: UUID?) -> Bool {
    place.preview.folderPath(to: folder).contains { place.leftOut.contains($0.id) }
  }

}

/// Bookmarks and history do not live in the sidebar. They show here on the way, and end in the
/// Library at its foot.
private struct ImportGateLibraryRows: View {
  let library: ImportGateModel.Place.Library
  let limit: Int
  @Environment(\.gateText) private var text

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Divider().padding(.vertical, 5)
      if library.bookmarks > 0 {
        Group {
          row("bookmark", text.string("Bookmarks"), count: library.bookmarks).fontWeight(.medium)
          ForEach(library.folders.prefix(limit), id: \.self) { folder in
            row("folder", folder).padding(.leading, 17)
          }
        }
        .strikethrough(!library.takesBookmarks).opacity(library.takesBookmarks ? 1 : 0.7)
      }
      if library.historyPages > 0 {
        row("clock", text.string("History"), count: library.historyPages).fontWeight(.medium)
          .strikethrough(!library.takesHistory).opacity(library.takesHistory ? 1 : 0.7)
      }
    }
  }

  private func row(_ symbol: String, _ name: String, count: Int? = nil) -> some View {
    HStack(spacing: 8) {
      Image(systemName: symbol).frame(width: 16).accessibilityHidden(true)
      Text(verbatim: name).lineLimit(1)
      Spacer(minLength: 2)
      if let count { Text(verbatim: text.number(count)).foregroundStyle(.secondary) }
    }
    .padding(.horizontal, 7).frame(height: 27).accessibilityElement(children: .combine)
  }
}

/// A row that shows what a click does: a minus to leave it out, a plus to put it back.
private struct ImportGateEntryStyle: ToggleStyle {
  let height: CGFloat
  let indent: CGFloat

  func makeBody(configuration: Configuration) -> some View {
    Row(configuration: configuration, height: height, indent: indent)
  }

  private struct Row: View {
    let configuration: Configuration
    let height: CGFloat
    let indent: CGFloat
    @State private var isPointedAt = false

    var body: some View {
      let isOn = configuration.isOn
      Button {
        configuration.isOn.toggle()
      } label: {
        configuration.label
          .strikethrough(!isOn).opacity(isOn ? 1 : 0.7)
          .padding(.horizontal, 5).padding(.leading, indent).frame(height: height)
          .overlay(alignment: .trailing) {
            if isPointedAt || !isOn {
              Image(systemName: isOn ? "minus.circle.fill" : "plus.circle.fill")
                .symbolRenderingMode(.hierarchical).padding(.trailing, 4)
                .accessibilityHidden(true)
            }
          }
          .background(.primary.opacity(isPointedAt ? 0.07 : 0), in: .rect(cornerRadius: 8))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { isPointedAt = $0 }
    }
  }
}

/// Favorites as in the sidebar, up to four in a row.
private struct ImportGateFavorites: View {
  let tabs: [BrowserTab]
  let color: GateColor

  var body: some View {
    VStack(spacing: 7) {
      ForEach(rows, id: \.first?.id) { row in
        HStack(spacing: 7) {
          ForEach(row) { tab in
            ImportGateLetter(title: tab.displayName, color: color, size: 20)
              .frame(maxWidth: .infinity).frame(height: 36)
              .background(.primary.opacity(0.07), in: .rect(cornerRadius: 10))
              .help(tab.displayName)
              .accessibilityElement().accessibilityLabel(tab.displayName)
          }
        }
      }
    }
  }

  /// Rows of nearly the same length, so that no tile stands alone.
  private var rows: [ArraySlice<BrowserTab>] {
    let count = (tabs.count + 3) / 4
    return (0..<count).map { row in
      tabs[(row * tabs.count / count)..<((row + 1) * tabs.count / count)]
    }
  }
}

/// The first letter of a page, until its own icon is known.
private struct ImportGateLetter: View {
  let title: String
  let color: GateColor
  let size: CGFloat
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let isDark = colorScheme == .dark
    let ground = color.mixed(with: GateColor(isDark ? 0x15191A : 0xFFFFFF), isDark ? 0.6 : 0.74)
    let ink = color.mixed(with: GateColor(isDark ? 0xFFFFFF : 0x0C1512), isDark ? 0.7 : 0.55)
    Text(verbatim: letter).font(.system(size: size * 0.58, weight: .semibold))
      .foregroundStyle(ink.color).frame(width: size, height: size)
      .background(ground.color, in: .rect(cornerRadius: size * 0.31))
  }

  private var letter: String {
    title.first { $0.isLetter || $0.isNumber }.map { $0.uppercased() } ?? "•"
  }
}

/// The foot of the sidebar with a dot for each Space.
private struct ImportGateSidebarFoot: View {
  let places: [ImportGateModel.Place]
  let front: ImportGateModel.Place
  let landed: Int?

  var body: some View {
    HStack {
      Image(systemName: "archivebox")
      Spacer()
      HStack(spacing: 6) {
        ForEach(Array(dots.enumerated()), id: \.element.id) { number, place in
          if let landed, number >= landed {
            Circle().fill(.clear).frame(width: 6, height: 6)
          } else if place.id == front.id {
            SymbolImage(symbol: place.preview.symbol).font(.system(size: 13))
          } else {
            Circle().fill(.primary.opacity(0.36)).frame(width: 6, height: 6)
          }
        }
      }
      Spacer()
      Image(systemName: "plus")
    }
    .foregroundStyle(.secondary)
    .overlay(alignment: .top) { Divider() }
    .accessibilityHidden(true)
  }

  private var dots: [ImportGateModel.Place] {
    let chosen = places.filter { $0.includesItems || $0.id == front.id }
    let first = chosen.prefix(9)
    return first.contains { $0.id == front.id } ? Array(first) : [front] + chosen.prefix(8)
  }
}
