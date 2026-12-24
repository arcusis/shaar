// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The Spaces, folders, tabs and Favorites that another browser kept in its sidebar.
public struct ImportedSidebar: Equatable, Sendable {
  public let profiles: [ImportedSidebarProfile]
  public let notes: Notes
  /// The same for the open tabs, which arrive only when the person asks for them.
  public let openTabNotes: Notes

  /// What does not arrive as it was. Counted, so that the person can be told.
  public struct Notes: Equatable, Sendable {
    public internal(set) var refusedAddresses = 0
    public internal(set) var unknownEntries = 0
    public internal(set) var entriesOverLimit = 0

    public init() {}

    public var leftOut: Int { refusedAddresses + unknownEntries + entriesOverLimit }
  }

  public var isEmpty: Bool {
    profiles.allSatisfy { $0.spaces.isEmpty && $0.favorites.isEmpty }
  }
}

public struct ImportedSidebarProfile: Identifiable, Equatable, Sendable {
  public let id: String
  /// The name that the person gave, when it is known.
  public let name: String?
  public let favorites: [BrowserTab]
  public let spaces: [ImportedSpace]

  /// The Spaces to choose from. Favorites show above a Space, so a profile without one gets a
  /// Space for them.
  public func choices(from source: BrowserImportSource) -> [ImportedSpace] {
    guard spaces.isEmpty, !favorites.isEmpty else { return spaces }
    return [
      ImportedSpace(
        source: source, id: "favorites:\(id)", name: BrowserLocalization.string("Favorites"),
        symbol: "star.fill", color: nil, folders: [], pinnedTabs: [], openTabs: [])
    ]
  }
}

public struct ImportedSpace: Identifiable, Equatable, Sendable {
  public let source: BrowserImportSource
  /// The identity in that browser. It is the same each time the sidebar is read.
  public let id: String
  public let name: String
  public let symbol: String?
  public let color: SpaceRGBColor?
  public let folders: [BrowserFolder]
  public let pinnedTabs: [BrowserTab]
  public let openTabs: [BrowserTab]
}

/// Checks each entry of a foreign sidebar and keeps the whole import within its limits.
struct ImportedSidebarIntake {
  static let maximumSpaces = 500
  static let maximumFolders = 5_000
  static let maximumTabs = 20_000
  static let maximumDepth = 32
  static let maximumNameLength = 500

  var notes = ImportedSidebar.Notes()
  private var room = [
    Kind.space: maximumSpaces, .folder: maximumFolders, .tab: maximumTabs,
  ]

  private enum Kind { case space, folder, tab }

  mutating func hasRoomForSpace() -> Bool { takeRoom(for: .space) }

  mutating func folder(named name: String?, in parent: UUID?) -> BrowserFolder? {
    guard takeRoom(for: .folder) else { return nil }
    let name = Self.cleanName(name) ?? BrowserLocalization.string("Untitled folder")
    return BrowserFolder(name: name, parentID: parent)
  }

  /// `givenName` is the name that the person chose, `title` the one of the page.
  mutating func tab(
    address: String?, givenName: String? = nil, title: String? = nil, isPinned: Bool = true,
    in folder: UUID? = nil
  ) -> BrowserTab? {
    guard let url = address.flatMap(LibraryAddress.destination) else {
      notes.refusedAddresses += 1
      return nil
    }
    guard takeRoom(for: .tab) else { return nil }
    return BrowserTab(
      url: url, title: Self.cleanName(title), isPinned: isPinned,
      folderID: folder, givenName: Self.cleanName(givenName))
  }

  mutating func refuseUnknownEntry() { notes.unknownEntries += 1 }

  private mutating func takeRoom(for kind: Kind) -> Bool {
    guard let left = room[kind], left > 0 else {
      notes.entriesOverLimit += 1
      return false
    }
    room[kind] = left - 1
    return true
  }

  /// One line without control characters, or nil when nothing is left.
  static func cleanName(_ value: String?) -> String? {
    guard let value else { return nil }
    let scalars = value.unicodeScalars.prefix(maximumNameLength * 8).map {
      isLineOrControl($0) ? " " : $0
    }
    let line = String(String.UnicodeScalarView(scalars)).prefix(maximumNameLength)
    let name = line.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
  }

  private static func isLineOrControl(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .control, .lineSeparator, .paragraphSeparator: true
    default: false
    }
  }
}
