// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// One folder row of the tab list. It is built again only when something in it changed.
struct SidebarFolderItem: View, Equatable {
  let store: BrowserStore
  let folder: BrowserFolder
  let spaceID: UUID
  let indentation: CGFloat
  /// Whether the page on screen is in this folder or below it.
  let isActive: Bool
  let hasContents: Bool
  let path: String
  let targets: SidebarDropTargets
  let drafts: SidebarNameDrafts
  @Environment(\.sidebarReduceMotion) private var reduceMotion
  @Environment(\.sidebarWork) private var work
  @State private var isHovered = false

  nonisolated static func == (old: Self, new: Self) -> Bool {
    old.store === new.store && old.folder == new.folder && old.spaceID == new.spaceID
      && old.indentation == new.indentation && old.isActive == new.isActive
      && old.hasContents == new.hasContents && old.path == new.path
      && old.targets === new.targets && old.drafts === new.drafts
  }

  var body: some View {
    let _ = work?.countRow()
    Button {
      store.toggleFolder(folder.id, in: spaceID)
    } label: {
      label
    }
    .background { SidebarFolderPlate(folderID: folder.id, isHovered: isHovered, targets: targets) }
    .sidebarHover(folder.id, isHovered: $isHovered)
    .padding(.leading, indentation)
    .sidebarPageMotion(id: folder.id, reduceMotion: reduceMotion)
    .accessibilityLabel(
      ShellL10n.format(
        folder.isPinned ? "%@, pinned folder" : "%@, folder", arguments: [.string(folder.name)])
    )
    .accessibilityValue(ShellL10n.string(folder.isCollapsed ? "collapsed" : "expanded"))
    .help(path)
    .draggable(
      store.beginSidebarDrag(
        .folder(sessionID: store.dragSessionID, sourceSpaceID: spaceID, folderID: folder.id))
    )
    .dropDestination(for: SidebarTransfer.self) { items, _ in
      guard items.count == 1, let item = items.first else { return false }
      return store.acceptSidebarDrop(
        item, into: spaceID, pinned: folder.isPinned, folderID: folder.id)
    } isTargeted: { targeted in
      targets.folder = targets.folder.updatingTarget(folder.id, isActive: targeted)
    }
    .contextMenu {
      SidebarFolderMenu(store: store, folder: folder, spaceID: spaceID, drafts: drafts)
    }
  }

  private var label: some View {
    HStack(spacing: 8) {
      SidebarDisclosureChevron(isOpen: !folder.isCollapsed)
      Image(systemName: folder.isCollapsed ? "folder" : "folder.fill").font(.system(size: 12))
      VStack(alignment: .leading, spacing: 2) {
        Text(folder.name).font(.system(size: 13, weight: isActive ? .semibold : .regular))
          .lineLimit(1)
          .contentTransition(.identity)  // An animated weight goes to and fro before it settles.
        if !hasContents {
          ShellL10n.text("Drop tabs here").font(.system(size: 10)).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 0)
      if folder.isCollapsed && isActive {
        Circle().fill(Color.accentColor).frame(width: 5, height: 5)
      }
    }
    .padding(.horizontal, 10)
    .frame(
      height: hasContents ? SidebarRowGroup.folderHeight : SidebarRowGroup.emptyFolderHeight
    )
    .contentShape(Rectangle())
  }
}

/// The plate behind a folder row. A view of its own, so that a drag over the list draws the plates
/// and not the rows.
private struct SidebarFolderPlate: View {
  let folderID: UUID
  let isHovered: Bool
  let targets: SidebarDropTargets
  @Environment(\.sidebarReduceMotion) private var reduceMotion

  var body: some View {
    let takesDrop = targets.folder == folderID
    SidebarRowHighlight(isSelected: false, isHovered: isHovered && !takesDrop)
      .overlay {
        SidebarRowHighlight.shape.fill(Color.accentColor.opacity(0.16))
          .animation(SidebarMotion.highlight(reduceMotion: reduceMotion)) {
            $0.opacity(takesDrop ? 1 : 0)
          }
          .animation(SidebarMotion.rows(reduceMotion: reduceMotion)) {
            $0.scaleEffect(takesDrop ? 1 : 0.96)
          }
      }
  }
}

/// The menu of a folder row. It reads the store when it is opened, so the row does not have to.
private struct SidebarFolderMenu: View {
  let store: BrowserStore
  let folder: BrowserFolder
  let spaceID: UUID
  let drafts: SidebarNameDrafts

  var body: some View {
    if let space = store.session.spaces.first(where: { $0.id == spaceID }) { content(in: space) }
  }

  @ViewBuilder
  private func content(in space: BrowserSpace) -> some View {
    let siblings = SidebarFolderReorder.siblings(of: folder, in: space)
    Button(ShellL10n.string("Edit folder…"), icon: .edit) {
      store.showFolderEditor(.edit(spaceID: space.id, folderID: folder.id))
    }
    Button(ShellL10n.string("New Folder Inside"), icon: .newFolder) {
      drafts.begin(
        parentID: folder.id, section: folder.isPinned ? .pinned : .today, in: store.session)
    }
    Divider()
    Button(ShellL10n.string("Move up"), icon: .moveUp) { shiftFolder(in: space, by: -1) }.disabled(
      siblings.first?.id == folder.id)
    Button(ShellL10n.string("Move down"), icon: .moveDown) { shiftFolder(in: space, by: 1) }
      .disabled(siblings.last?.id == folder.id)
    if folder.parentID != nil {
      Button(ShellL10n.string("Move out one level"), icon: .moveOut) {
        let parent = space.folders.first { $0.id == folder.parentID }
        store.moveFolder(folder.id, from: space.id, to: space.id, parentID: parent?.parentID)
      }
    }
    Menu(ShellL10n.string("Move to Space"), icon: .moveToSpace) {
      let destinations = store.session.spaces.filter {
        $0.id != space.id && $0.profileID == space.profileID
      }
      if destinations.isEmpty { ShellL10n.text("No other spaces share this profile") }
      ForEach(destinations) { target in
        Button {
          store.moveFolder(folder.id, from: space.id, to: target.id)
        } label: {
          Label {
            Text(target.name)
          } icon: {
            SymbolImage.forMenu(target.symbol)
          }
        }
      }
    }
  }

  private func shiftFolder(in space: BrowserSpace, by offset: Int) {
    let siblings = SidebarFolderReorder.siblings(of: folder, in: space)
    guard let index = siblings.firstIndex(where: { $0.id == folder.id }),
      siblings.indices.contains(index + offset)
    else { return }
    let before = siblings.insertionAnchor(movingIndex: index, by: offset)
    store.moveFolder(
      folder.id, from: space.id, to: space.id, parentID: folder.parentID, before: before)
  }
}
