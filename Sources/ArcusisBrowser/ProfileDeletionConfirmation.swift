// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct ProfileDeletionConfirmation: View {
  let profile: BrowserSettingsProfile
  let profiles: [BrowserSettingsProfile]
  let onDeleteProfile: (UUID, UUID?) async throws -> Void
  let onDismiss: () -> Void
  @State private var destinationID: UUID?
  @State private var removeSpaces: Bool
  @State private var deleting = false
  @State private var deleted = false
  @State private var deletionFailure: String?

  init(
    profile: BrowserSettingsProfile, profiles: [BrowserSettingsProfile], removeSpaces: Bool = false,
    onDeleteProfile: @escaping (UUID, UUID?) async throws -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.profile = profile
    self.profiles = profiles
    self.onDeleteProfile = onDeleteProfile
    self.onDismiss = onDismiss
    _destinationID = State(
      initialValue: Self.initialDestinationID(for: profile.id, in: profiles))
    _removeSpaces = State(initialValue: removeSpaces)
  }

  static func initialDestinationID(
    for profileID: UUID, in profiles: [BrowserSettingsProfile]
  ) -> UUID? {
    profiles.first(where: { $0.id != profileID })?.id
  }

  var body: some View {
    SettingsQuestion(
      title: SettingsL10n.format("Delete %@?", .string(profile.name)),
      message: SettingsL10n.string(
        "This deletes the favorites and settings of this profile, and its cookies, website data, history, cached files and extensions. You cannot undo this."
      )
    ) {
      Picker(SettingsL10n.string("Spaces"), selection: $removeSpaces) {
        Text(SettingsL10n.string("Move Spaces")).tag(false)
        Text(SettingsL10n.string("Remove Spaces and close their tabs")).tag(true)
      }
      .disabled(deleting)
      if removeSpaces {
        Text(SettingsL10n.string("All Spaces using this profile and their tabs will be removed."))
        Text(
          SettingsL10n.string(
            "If no Spaces remain, an empty Space is created for a remaining profile."))
      } else {
        Picker(SettingsL10n.string("Move Spaces to"), selection: $destinationID) {
          ForEach(profiles.filter { $0.id != profile.id }) { candidate in
            Text(candidate.name).tag(Optional(candidate.id))
          }
        }
        .disabled(deleting)
      }
      if let deletionFailure {
        Text(deletionFailure)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      }
    } actions: {
      Button(SettingsL10n.string(deleted ? "Done" : "Cancel"), role: .cancel, action: onDismiss)
        .keyboardShortcut(.cancelAction)
        .disabled(deleting)
      Button(
        SettingsL10n.string(deleting ? "Deleting…" : "Delete"), role: .destructive, action: delete
      )
      .disabled(deleting || deleted || (!removeSpaces && destinationID == nil))
    }
    .interactiveDismissDisabled(deleting)
  }

  private func delete() {
    let destination = removeSpaces ? nil : destinationID
    deleting = true
    deletionFailure = nil
    Task {
      do {
        try await onDeleteProfile(profile.id, destination)
        onDismiss()
      } catch is SavedCopiesError {
        deleted = true
        deletionFailure = SettingsL10n.string(
          "The profile was deleted, but some saved copies of its windows could not be removed.")
      } catch is LastProfileError {
        deleted = true
        deletionFailure = SettingsL10n.string(
          "The data of this profile was deleted. Shaar needs one profile, so this one stays, empty."
        )
      } catch {
        deletionFailure = SettingsL10n.string("Could not delete the profile. Try again.")
      }
      deleting = false
    }
  }
}
