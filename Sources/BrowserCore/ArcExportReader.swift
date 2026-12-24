// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Reads the list that Export Data in Arc writes: a heading for each Space, deeper headings for its
/// folders, and one address on each line. Titles, icons, colors and profiles are not in it.
struct ArcExportReader {
  private struct Draft {
    let id: String
    let name: String
    var folders: [BrowserFolder] = []
    var tabs: [BrowserTab] = []

    var space: ImportedSpace {
      ImportedSpace(
        source: .arc, id: id, name: name, symbol: nil, color: nil, folders: folders,
        pinnedTabs: tabs,
        openTabs: [])
    }
  }

  /// Heads the pages outside of folders: Favorites, pinned tabs and open tabs in one list.
  private static let looseListName = "Favorites"

  private var intake = ImportedSidebarIntake()
  private var drafts: [Draft] = []
  private var namesUsed: [String: Int] = [:]
  /// The open folder of each heading level, from the second level on.
  private var path: [UUID?] = []
  private var skipsSpace = false

  static func read(_ data: Data) throws -> ImportedSidebar {
    guard let text = String(data: data, encoding: .utf8) else {
      throw BrowserImport.ImportError.unsupported
    }
    var reader = ArcExportReader()
    text.enumerateLines { line, _ in reader.read(line) }
    guard !reader.drafts.isEmpty else { throw BrowserImport.ImportError.unsupported }
    let profile = ImportedSidebarProfile(
      id: ArcSidebar.firstProfileID, name: nil, favorites: [], spaces: reader.drafts.map(\.space))
    return ImportedSidebar(profiles: [profile], notes: reader.intake.notes, openTabNotes: .init())
  }

  private mutating func read(_ line: String) {
    let level = line.prefix { $0 == "#" }.count
    if level > 0, line.dropFirst(level).first == " " {
      heading(String(line.dropFirst(level + 1)), level: level)
    } else if line.hasPrefix("- ") {
      page(String(line.dropFirst(2)))
    }
  }

  private mutating func heading(_ text: String, level: Int) {
    guard level > 1 else { return startSpace(text) }
    guard !drafts.isEmpty, !skipsSpace else { return }
    if level == 2, path.isEmpty, text == Self.looseListName {
      path = [nil]
      return
    }
    path = Array(path.prefix(level - 2))
    let parent = path.last ?? nil
    let folder =
      path.count < ImportedSidebarIntake.maximumDepth ? intake.folder(named: text, in: parent) : nil
    if let folder { drafts[drafts.count - 1].folders.append(folder) }
    path.append(folder?.id ?? parent)
  }

  private mutating func startSpace(_ text: String) {
    path = []
    skipsSpace = !intake.hasRoomForSpace()
    guard !skipsSpace else { return }
    let name =
      ImportedSidebarIntake.cleanName(text) ?? BrowserLocalization.string("Untitled Space")
    let number = namesUsed[name, default: 0] + 1
    namesUsed[name] = number
    drafts.append(Draft(id: "\(name) #\(number)", name: name))
  }

  private mutating func page(_ text: String) {
    guard !drafts.isEmpty, !skipsSpace else { return }
    let link = Self.link(text.trimmingCharacters(in: .whitespaces))
    let tab = intake.tab(address: link.address, title: link.title, in: path.last ?? nil)
    if let tab { drafts[drafts.count - 1].tabs.append(tab) }
  }

  /// A bare address, one in angle brackets, or a link with its title.
  private static func link(_ text: String) -> (title: String?, address: String) {
    if text.hasPrefix("["), text.hasSuffix(")"), let middle = text.range(of: "](") {
      let title = text[text.index(after: text.startIndex)..<middle.lowerBound]
      return (String(title), String(text[middle.upperBound...].dropLast()))
    }
    if text.hasPrefix("<"), text.hasSuffix(">") {
      return (nil, String(text.dropFirst().dropLast()))
    }
    return (pageName(text), text)
  }

  /// The host and path, because many pages of one website would otherwise look the same.
  private static func pageName(_ address: String) -> String? {
    guard let url = URL(string: address), let host = url.host() else { return nil }
    return url.path().count > 1 ? host + url.path() : host
  }
}
