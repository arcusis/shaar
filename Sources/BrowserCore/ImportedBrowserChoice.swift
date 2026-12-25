// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension ImportedBrowser {
  /// Reads what a person chose by hand: the data folder of the browser, the folder of one profile,
  /// or a file with bookmarks.
  public static func readChosen(_ url: URL, source: BrowserImportSource) throws -> ImportedBrowser {
    let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    if isFolder {
      do { return try read(url, source: source) } catch BrowserImport.ImportError.unsupported {}
    }
    let library = try BrowserImport.read(url, source: source)
    guard !library.items.isEmpty else { throw BrowserImport.ImportError.unsupported }
    return single(url, library: library, source: source, isFolder: isFolder)
  }

  public static func readChosenOffMain(_ url: URL, source: BrowserImportSource) async throws
    -> ImportedBrowser
  {
    try await BrowserImport.performOffMain { try readChosen(url, source: source) }
  }

  /// One profile with one Space. A file has no tabs, and nobody misses them there.
  private static func single(
    _ url: URL, library: BrowserImportBatch, source: BrowserImportSource, isFolder: Bool
  ) -> ImportedBrowser {
    var intake = ImportedSidebarIntake()
    var openTabNotes = ImportedSidebar.Notes()
    let tabs = isFolder ? BrowserProfileTabs.read(profileAt: url, source: source) : ForeignTabs()
    let id = url.lastPathComponent
    let space = (tabs ?? ForeignTabs()).named(from: library.history).space(
      of: source, id: id, name: source.title, intake: &intake, openTabNotes: &openTabNotes)
    let profile = ImportedSidebarProfile(id: id, name: nil, favorites: [], spaces: [space])
    return ImportedBrowser(
      sidebar: ImportedSidebar(
        profiles: [profile], notes: intake.notes, openTabNotes: openTabNotes),
      libraries: [id: library], profilesWithoutTabs: tabs == nil ? [id] : [])
  }
}

extension BrowserImportBatch {
  /// The folders at the top of the bookmarks, in their order, to show what comes along.
  public var topFolders: [String] {
    var known: Set<String> = []
    return bookmarks.compactMap(\.folderComponents?.first).filter { known.insert($0).inserted }
  }

  /// Without the parts that the person leaves out.
  public func keeping(bookmarks keepsBookmarks: Bool, history keepsHistory: Bool)
    -> BrowserImportBatch
  {
    BrowserImportBatch(
      source: source, items: items.filter { $0.kind == .history ? keepsHistory : keepsBookmarks },
      warnings: warnings)
  }
}
