// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

enum BookmarkEditorAccessibility {
  static func busyLabel(language: BrowserLanguage = .currentLaunchLanguage) -> String {
    BrowserLocalization.string("Updating bookmarks…", table: "Panels", language: language)
  }
}

struct BookmarkEditor: View {
  let store: BrowserStore
  let route: BookmarkEditorRoute
  @Environment(\.dismiss) private var dismiss
  @State private var title: String
  @State private var address: String
  @State private var parentID: UUID?
  @State private var error: String?
  @State private var removing = false
  @FocusState private var nameIsFocused: Bool

  init(store: BrowserStore, route: BookmarkEditorRoute) {
    self.store = store
    self.route = route
    let item = store.library.bookmarks[route.profileID]?.items.first { $0.id == route.itemID }
    switch route.mode {
    case .newBookmark(_, let title, let address):
      _title = State(initialValue: title)
      _address = State(initialValue: address)
    case .newFolder:
      _title = State(initialValue: "")
      _address = State(initialValue: "")
    case .edit:
      _title = State(initialValue: item?.title ?? "")
      _address = State(initialValue: item?.address ?? "")
    }
    _parentID = State(initialValue: route.parentID ?? item?.parentID)
  }

  private var tree: BookmarkTree? { store.library.bookmarks[route.profileID] }
  private var item: BrowserBookmark? { tree?.items.first { $0.id == route.itemID } }

  private func isFolder(for currentItem: BrowserBookmark?) -> Bool {
    if case .newFolder = route.mode { return true }
    return currentItem?.isFolder == true
  }

  private func heading(isFolder: Bool) -> String {
    guard route.itemID == nil else { return PanelsL10n.string("Edit bookmark") }
    return PanelsL10n.string(isFolder ? "New bookmark folder" : "Add bookmark")
  }

  private var busy: Bool {
    store.library.mutating.contains(LibraryKey(profileID: route.profileID, section: .bookmarks))
  }

  private func canSave(isFolder: Bool) -> Bool {
    route.matches(store) && tree != nil
      && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (isFolder
        || LibraryAddress.destination(address.trimmingCharacters(in: .whitespacesAndNewlines))
          != nil)
      && !busy
  }

  static let headingTraits: AccessibilityTraits = .isHeader

  static func parentFolderPath(
    in tree: BookmarkTree,
    for itemID: UUID?,
    onVisit: (() -> Void)? = nil
  ) -> String? {
    guard let itemID else { return nil }
    let targetParentID = tree.items.first { entry in
      onVisit?()
      return entry.id == itemID
    }?.parentID
    guard let targetParentID else { return nil }
    return tree.items.first { entry in
      onVisit?()
      return entry.id == targetParentID
    }?.path
  }

  var body: some View {
    let currentItem = item
    let folder = isFolder(for: currentItem)
    let saveEnabled = canSave(isFolder: folder)
    VStack(alignment: .leading, spacing: 18) {
      Label(
        heading(isFolder: folder),
        systemImage: folder ? "folder" : "star"
      )
      .font(.title2.weight(.semibold))
      .accessibilityAddTraits(Self.headingTraits)
      Text(PanelsL10n.format("%@ profile", .string(store.profileName)))
        .font(.callout).foregroundStyle(.secondary)
      TextField(PanelsL10n.string("Name"), text: $title)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel(PanelsL10n.string("Name"))
        .focused($nameIsFocused)
        .onSubmit { submit(isFolder: folder) }
      if !folder {
        TextField(PanelsL10n.string("https://example.com"), text: $address).textFieldStyle(
          .roundedBorder
        )
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityLabel(PanelsL10n.string("Bookmark address")).onSubmit {
          submit(isFolder: folder)
        }
      }
      if let tree {
        if route.itemID == nil {
          Picker(
            PanelsL10n.string("Folder"),
            selection: Binding(get: { parentID ?? tree.otherID }, set: { parentID = $0 })
          ) {
            ForEach(tree.items.filter(\.isFolder)) { folder in
              Text(folder.path).environment(\.layoutDirection, .leftToRight).tag(folder.id)
            }
          }
        } else {
          let targetParentID = currentItem?.parentID
          LabeledContent {
            Text(
              targetParentID.flatMap { id in tree.items.first { $0.id == id }?.path }
                ?? PanelsL10n.string("Unavailable")
            ).environment(\.layoutDirection, .leftToRight)
          } label: {
            Text(PanelsL10n.string("Folder"))
          }
        }
      }
      if !route.matches(store) {
        Text(PanelsL10n.string("This bookmark context is no longer available.")).foregroundStyle(
          .secondary)
      }
      if let message = error ?? store.library.notice(route.profileID, section: .bookmarks) {
        Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(
          horizontal: false, vertical: true)
      }
      HStack {
        if route.itemID != nil {
          Button(PanelsL10n.string("Delete…"), role: .destructive) { removing = true }.disabled(
            busy || !route.matches(store))
        }
        Spacer()
        if busy {
          ProgressView().controlSize(.small)
            .accessibilityLabel(BookmarkEditorAccessibility.busyLabel())
        }
        Button(PanelsL10n.string("Cancel"), role: .cancel) { dismiss() }
        Button(PanelsL10n.string("Save")) { submit(isFolder: folder) }.keyboardShortcut(
          .defaultAction
        ).disabled(!saveEnabled)
      }
    }
    .padding(28).frame(width: 460).background(Color(nsColor: .windowBackgroundColor))
    .onAppear { nameIsFocused = true }
    .confirmationDialog(
      PanelsL10n.string(
        folder ? "Delete this bookmark folder and its contents?" : "Delete this bookmark?"),
      isPresented: $removing
    ) {
      Button(PanelsL10n.string("Delete"), role: .destructive) {
        if let id = route.itemID { store.deleteBookmark(id, profileID: route.profileID) }
      }
    } message: {
      Text(
        PanelsL10n.string("Saved bookmarks are removed from this profile. Open pages stay open."))
    }
  }

  private func submit(isFolder: Bool) {
    guard canSave(isFolder: isFolder) else { return }
    error = nil
    let saved = store.saveBookmark(route, title: title, address: address, parentID: parentID)
    let notice = store.library.notice(route.profileID, section: .bookmarks)
    if !saved, notice != BrowserLibraryModel.noRoomForBookmarks() {
      error = PanelsL10n.string(
        "The bookmark could not be saved. Check its name, address, and folder.")
    }
  }
}
