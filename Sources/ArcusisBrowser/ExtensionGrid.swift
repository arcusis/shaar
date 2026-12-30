// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// What the menu of an extension in the panel offers.
struct ExtensionMenuItem: Identifiable {
  enum Kind { case normal, destructive, divider }

  let title: String
  var kind = Kind.normal
  var action: @MainActor () -> Void = {}
  var id: String { title }

  static func divider(_ number: Int) -> ExtensionMenuItem {
    ExtensionMenuItem(title: "divider \(number)", kind: .divider)
  }
}

/// The panel of the Extensions button: every extension of the profile as a large icon.
struct ExtensionGrid: View {
  static let columns = 4
  /// With fewer extensions the whole panel is one look.
  static let searchedFrom = 9

  struct Group: Identifiable {
    let id: String
    let title: String?
    let items: [ManagedExtension]
  }

  let extensions: [ManagedExtension]
  /// Pinned extensions that the toolbar has no room for. They stand first.
  let withoutRoom: Set<String>
  let profileName: String
  let hasManyProfiles: Bool
  let icons: [String: NSImage]
  let canRun: Bool
  let showsFocusRingInitially: Bool
  let initialFocusedID: String?
  let currentEvent: () -> NSEvent?
  let run: (ManagedExtension) -> Void
  let menu: (ManagedExtension) -> [ExtensionMenuItem]
  @State private var query = ""
  @State private var showsFocusRing: Bool
  @FocusState private var focused: String?
  @Environment(\.layoutDirection) private var layoutDirection

  init(
    extensions: [ManagedExtension],
    withoutRoom: Set<String>,
    profileName: String,
    hasManyProfiles: Bool,
    icons: [String: NSImage],
    canRun: Bool,
    showsFocusRingInitially: Bool = false,
    initialFocusedID: String? = nil,
    currentEvent: @escaping () -> NSEvent? = { NSApp?.currentEvent },
    run: @escaping (ManagedExtension) -> Void,
    menu: @escaping (ManagedExtension) -> [ExtensionMenuItem]
  ) {
    self.extensions = extensions
    self.withoutRoom = withoutRoom
    self.profileName = profileName
    self.hasManyProfiles = hasManyProfiles
    self.icons = icons
    self.canRun = canRun
    self.showsFocusRingInitially = showsFocusRingInitially
    self.initialFocusedID = initialFocusedID
    self.currentEvent = currentEvent
    self.run = run
    self.menu = menu
    _showsFocusRing = State(initialValue: showsFocusRingInitially)
  }

  /// Whether `event` is a keyboard press or release.
  static func isKeyboardEvent(_ event: NSEvent?) -> Bool {
    guard let type = event?.type else { return false }
    return type == .keyDown || type == .keyUp
  }

  /// Opening with the keyboard or VoiceOver shows the focus ring right away; opening with the mouse
  /// hides it until the user navigates with the keyboard.
  static func showsFocusRingOnOpen(
    event: NSEvent? = NSApp?.currentEvent,
    isVoiceOverEnabled: Bool = NSWorkspace.shared.isVoiceOverEnabled
  ) -> Bool {
    if isKeyboardEvent(event) { return true }
    return event == nil && isVoiceOverEnabled
  }

  static func groups(
    _ extensions: [ManagedExtension], withoutRoom: Set<String>, profileName: String
  ) -> [Group] {
    let on = extensions.filter(\.enabled)
    let hidden = on.filter { withoutRoom.contains($0.id) }
    let others = on.filter { !withoutRoom.contains($0.id) }
    return [
      Group(
        id: "hidden", title: PanelsL10n.string("Pinned, no room in the toolbar"), items: hidden),
      Group(
        id: "on",
        title: hidden.isEmpty ? nil : PanelsL10n.format("On in %@", .string(profileName)),
        items: others),
      Group(
        id: "off", title: PanelsL10n.format("Off in %@", .string(profileName)),
        items: extensions.filter { !$0.enabled }),
    ].filter { !$0.items.isEmpty }
  }

  private var found: [ManagedExtension] {
    query.isEmpty ? extensions : extensions.filter { $0.name.localizedStandardContains(query) }
  }

  var body: some View {
    let groups = Self.groups(found, withoutRoom: withoutRoom, profileName: profileName)
    VStack(alignment: .leading, spacing: 9) {
      Text(title).font(.headline).accessibilityAddTraits(ExtensionManagerPanel.headingTraits)
      if extensions.count >= Self.searchedFrom { searchField }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 14)
    .padding(.top, 12)
    .padding(.bottom, 8)
    if groups.isEmpty {
      nothingToShow
    } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(groups) { group in
            if let title = group.title {
              HStack(spacing: 6) {
                Text(title).fontWeight(.semibold).foregroundStyle(.secondary)
                Text(group.items.count, format: .number).foregroundStyle(.tertiary)
              }
              .font(.caption)
              .accessibilityElement(children: .combine)
              .accessibilityAddTraits(.isHeader)
              .padding(.horizontal, 4)
              .padding(.top, 4)
            }
            LazyVGrid(
              columns: Array(
                repeating: GridItem(.flexible(), spacing: 4), count: Self.columns), spacing: 8
            ) {
              ForEach(group.items, content: tile)
            }
          }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
      }
      .frame(maxHeight: 420)
      .fixedSize(horizontal: false, vertical: true)
      .onChange(of: focused) { _, newValue in
        if newValue != nil, Self.isKeyboardEvent(currentEvent()) {
          showsFocusRing = true
        }
      }
    }
  }

  private var title: String {
    hasManyProfiles
      ? PanelsL10n.format("Extensions in %@", .string(profileName))
      : PanelsL10n.string("Extensions")
  }

  private var searchField: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField(PanelsL10n.string("Search extensions"), text: $query)
        .textFieldStyle(.plain)
        .onSubmit { found.first(where: \.enabled).map(open) }
        .accessibilityIdentifier("extensions.search")
    }
    .padding(.horizontal, 7)
    .frame(height: 24)
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
  }

  private var nothingToShow: some View {
    ContentUnavailableView(
      PanelsL10n.string(query.isEmpty ? "No Extensions" : "No extensions found"),
      systemImage: "puzzlepiece.extension"
    )
    .frame(height: 150)
  }

  private func open(_ item: ManagedExtension) {
    guard item.enabled, canRun else { return }
    run(item)
  }

  private var activeFocusID: String? { focused ?? initialFocusedID }

  private func tile(_ item: ManagedExtension) -> some View {
    ExtensionTile(
      item: item, icon: icons[item.id], isFocused: showsFocusRing && activeFocusID == item.id,
      canRun: canRun, open: { open(item) }, menu: { menu(item) }
    )
    .focused($focused, equals: item.id)
    .onKeyPress(.tab, phases: .down) { _ in
      showsFocusRing = true
      return .ignored
    }
    .onMoveCommand { move($0, from: item) }
  }

  /// The arrow keys go through the icons as they stand, over the edges of the groups too.
  private func move(_ direction: MoveCommandDirection, from item: ManagedExtension) {
    showsFocusRing = true
    let groups = Self.groups(found, withoutRoom: withoutRoom, profileName: profileName)
    focused =
      Self.neighbor(
        of: item.id, in: groups.map { $0.items.map(\.id) }, direction,
        isRightToLeft: layoutDirection == .rightToLeft) ?? focused
  }

  static func neighbor(
    of id: String, in groups: [[String]], _ direction: MoveCommandDirection, isRightToLeft: Bool
  ) -> String? {
    let rows = groups.flatMap { group in
      stride(from: 0, to: group.count, by: columns).map {
        Array(group[$0..<min($0 + columns, group.count)])
      }
    }
    guard let row = rows.firstIndex(where: { $0.contains(id) }),
      let column = rows[row].firstIndex(of: id)
    else { return nil }
    let all = rows.flatMap { $0 }
    let place = rows[..<row].reduce(0) { $0 + $1.count } + column
    let forward: MoveCommandDirection = isRightToLeft ? .left : .right
    switch direction {
    case .up: return row > 0 ? rows[row - 1][min(column, rows[row - 1].count - 1)] : nil
    case .down:
      return row + 1 < rows.count ? rows[row + 1][min(column, rows[row + 1].count - 1)] : nil
    case .left, .right:
      let next = direction == forward ? place + 1 : place - 1
      return all.indices.contains(next) ? all[next] : nil
    @unknown default: return nil
    }
  }
}
