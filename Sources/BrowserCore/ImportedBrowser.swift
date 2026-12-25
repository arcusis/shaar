// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Everything that can come along from Chrome, Edge, Brave or Firefox, profile by profile.
public struct ImportedBrowser: Equatable, Sendable {
  /// One Space for each profile.
  public let sidebar: ImportedSidebar
  /// Bookmarks and history by the identity of the profile in `sidebar`.
  public let libraries: [String: BrowserImportBatch]
  /// Profiles whose tabs could not be read, for example because the browser encrypts them.
  public let profilesWithoutTabs: Set<String>

  /// `folder` is the data folder of the browser, with all its profiles.
  public static func read(_ folder: URL, source: BrowserImportSource) throws -> ImportedBrowser {
    var intake = ImportedSidebarIntake()
    var openTabNotes = ImportedSidebar.Notes()
    var profiles: [ImportedSidebarProfile] = []
    var libraries: [String: BrowserImportBatch] = [:]
    var withoutTabs: Set<String> = []
    for profile in try BrowserProfileList.read(folder, source: source) {
      try Task<Never, Never>.checkCancellation()
      let library = try library(of: profile, source: source)
      let tabs = BrowserProfileTabs.read(profileAt: profile.url, source: source)
      guard library != nil || tabs != nil, intake.hasRoomForSpace() else { continue }
      libraries[profile.id] = library
      if tabs == nil { withoutTabs.insert(profile.id) }
      let named = (tabs ?? ForeignTabs()).named(from: library?.history ?? [])
      let space = named.space(
        of: source, id: profile.id, name: profile.name ?? source.title, intake: &intake,
        openTabNotes: &openTabNotes)
      profiles.append(
        ImportedSidebarProfile(id: profile.id, name: profile.name, favorites: [], spaces: [space]))
    }
    guard !profiles.isEmpty else { throw BrowserImport.ImportError.unsupported }
    return ImportedBrowser(
      sidebar: ImportedSidebar(
        profiles: profiles, notes: intake.notes, openTabNotes: openTabNotes),
      libraries: libraries, profilesWithoutTabs: withoutTabs)
  }

  /// Reads without blocking the caller's actor.
  public static func readOffMain(_ folder: URL, source: BrowserImportSource) async throws
    -> ImportedBrowser
  {
    try await BrowserImport.performOffMain { try read(folder, source: source) }
  }

  /// Nil for a profile that was never used or is damaged. A refusal of macOS holds for all of them.
  private static func library(of profile: BrowserProfileFolder, source: BrowserImportSource) throws
    -> BrowserImportBatch?
  {
    do {
      return try BrowserImport.readProfile(at: profile.url, source: source)
    } catch BrowserImport.ImportError.accessDenied {
      throw BrowserImport.ImportError.accessDenied
    } catch {
      return nil
    }
  }
}
