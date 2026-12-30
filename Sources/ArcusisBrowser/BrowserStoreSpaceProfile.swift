// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// Shared Space actions for the library and sidebar.
struct SpaceMenuContent: View {
  let store: BrowserStore
  let space: BrowserSpace

  static func canDeleteSpace(spaceCount: Int) -> Bool { spaceCount > 1 }

  var body: some View {
    Button(ShellL10n.string("Change Space Icon…"), icon: .changeIcon) { edit(.icon) }
    Button(ShellL10n.string("Rename Space…"), icon: .rename) { edit(.name) }
    Button(ShellL10n.string("Edit Theme Color…"), icon: .themeColor) { edit(.theme) }
    if !store.isPrivate { profileMenu }
    Divider()
    Button(ShellL10n.string("New Folder"), icon: .newFolder) {
      store.perform(.space(space.id))
      store.showFolderEditor(.create(spaceID: space.id, parentID: nil))
    }
    Divider()
    shiftButton("Move left", icon: .moveLeft, by: isRightToLeft ? 1 : -1)
    shiftButton("Move right", icon: .moveRight, by: isRightToLeft ? -1 : 1)
    Divider()
    Button(ShellL10n.string("Delete Space"), icon: .delete, role: .destructive) {
      store.spacePendingDeletion = space.id
    }
    .disabled(!Self.canDeleteSpace(spaceCount: store.session.spaces.count))
  }

  private var profileMenu: some View {
    Menu(ShellL10n.string("Set Profile"), icon: .profile) {
      ForEach(store.session.profiles) { profile in
        Toggle(
          isOn: Binding(
            get: { profile.id == space.profileID },
            set: { selected in if selected { _ = store.setSpaceProfile(space.id, to: profile.id) } }
          )
        ) {
          let account = store.preferences.accounts(for: profile.id).identityAccount
          ProfileIdentityLabel(profile: profile, account: account)
        }
      }
      Divider()
      Button(ShellL10n.string("New Profile…"), icon: .newProfile) { store.onNewProfile?(space.id) }
        .disabled(store.onNewProfile == nil)
    }
  }

  private var isRightToLeft: Bool { BrowserLanguage.currentLaunchLanguage.isRightToLeft }

  private func shiftButton(_ title: String, icon: MenuActionIcon, by offset: Int) -> some View {
    Button(ShellL10n.string(title), icon: icon) { store.shiftSpace(space.id, by: offset) }
      .disabled(!store.canShiftSpace(space.id, by: offset))
  }

  private func edit(_ focus: SpaceEditorFocus) {
    store.spaceEditorFocus = focus
    store.spaceEditor = .edit(space.id)
  }
}

/// Dialogs the Space menu asks for. They live on the window because a menu discards its own
/// views, and any dialog attached to them, as soon as it closes.
struct SpaceMenuDialogs: ViewModifier {
  let store: BrowserStore

  func body(content: Content) -> some View {
    content
      .confirmationDialog(
        ShellL10n.format(
          "Delete %@?",
          arguments: [.string(space(store.spacePendingDeletion)?.name ?? ShellL10n.string("Space"))]
        ),
        isPresented: isPending(\.spacePendingDeletion),
        presenting: store.spacePendingDeletion
      ) { id in
        Button(ShellL10n.string("Delete Space"), role: .destructive) { _ = store.removeSpace(id) }
      } message: { id in
        Text(store.spaceRemovalImpact(id).message)
      }
  }

  private func space(_ id: UUID?) -> BrowserSpace? {
    store.session.spaces.first { $0.id == id }
  }

  private func isPending(_ request: ReferenceWritableKeyPath<BrowserStore, UUID?>) -> Binding<Bool>
  {
    Binding(
      get: { store[keyPath: request] != nil },
      set: { if !$0 { store[keyPath: request] = nil } })
  }
}
