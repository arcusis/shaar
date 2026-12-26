// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import os

/// Deletes what a sign-in left on the disk for a profile that was never created: cookies and tokens
/// that no list shows, so that nobody else could delete them.
///
/// The profile is noted before its first page opens. After a crash or a quit in between, the next
/// start finds the note and deletes the data then.
@MainActor
final class UnsavedProfileData {
  private static let key = "unsavedProfiles"

  private let backend: any ProfileSettingsBackend
  private let directory: (UUID) -> URL?
  private let removeDirectory: ProfileDirectoryRemovalOperation
  private let defaults: UserDefaults?
  private let pause: Duration
  private(set) var noted: Set<UUID>

  /// Without `defaults` the notes last only as long as this process.
  init(
    backend: any ProfileSettingsBackend, directory: @escaping (UUID) -> URL?,
    removeDirectory: @escaping ProfileDirectoryRemovalOperation = { directory in
      try await ProfileDataDirectoryRemoval.removeIfPresent(at: directory)
      ProfileDataDirectoryRemoval.watchForRecreation(at: directory)
    },
    defaults: UserDefaults?, pause: Duration = .milliseconds(250)
  ) {
    self.backend = backend
    self.directory = directory
    self.removeDirectory = removeDirectory
    self.defaults = defaults
    self.pause = pause
    noted = Set(
      (defaults?.stringArray(forKey: Self.key) ?? []).compactMap(UUID.init(uuidString:)))
  }

  func note(_ id: UUID) {
    noted.insert(id)
    save()
  }

  /// The profile is created now, or nothing of it is left.
  func forget(_ id: UUID) {
    noted.remove(id)
    save()
  }

  private func save() {
    defaults?.set(
      noted.isEmpty ? nil : noted.map(\.uuidString).sorted(), forKey: Self.key)
  }

  /// The sign-in windows need a moment to close, and the engine deletes no profile with a window.
  /// What does not work now is tried again after the next start.
  func delete(_ id: UUID) async {
    let folder = directory(id)
    do {
      try await backend.loadProfile(id)
      try await deleteInEngine(id)
      try await removeDirectory(folder)
      forget(id)
    } catch {
      let message = error.localizedDescription
      Logger(subsystem: "com.arcusis.browser", category: "profiles").error(
        "Data of a profile that was not created is still there: \(message, privacy: .private)")
    }
  }

  private func deleteInEngine(_ id: UUID, attempts: Int = 40) async throws {
    for attempt in 1...attempts {
      do { return try await backend.deleteProfile(id) } catch {
        guard attempt < attempts else { throw error }
        try await Task.sleep(for: pause)
      }
    }
  }

  /// A noted profile that is saved after all keeps its data.
  func deleteLeftBehind(savedProfiles: Set<UUID>) async {
    for id in noted {
      if savedProfiles.contains(id) { forget(id) } else { await delete(id) }
    }
  }
}
