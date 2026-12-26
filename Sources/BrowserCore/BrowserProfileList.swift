// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation

/// A profile of another browser, with the name that its person knows.
public struct BrowserProfileFolder: Identifiable, Equatable, Sendable {
  /// The name of the folder. It stays the same when the person renames the profile.
  public let id: String
  public let name: String?
  public let url: URL
}

/// Lists the profiles in the data folder of another browser.
public enum BrowserProfileList {
  /// Where the browser keeps its profiles, or nil when it has no such list.
  public static func usualFolder(of source: BrowserImportSource) -> URL? {
    let path: String
    switch source {
    case .chrome: path = "Google/Chrome"
    case .edge: path = "Microsoft Edge"
    case .brave: path = "BraveSoftware/Brave-Browser"
    case .firefox: path = "Firefox"
    case .arc, .safari: return nil
    }
    return home?.appending(path: "Library/Application Support/\(path)", directoryHint: .isDirectory)
  }

  /// Where Safari keeps its bookmarks and history. It has no list of profiles there.
  public static var safariFolder: URL? {
    home?.appending(path: "Library/Safari", directoryHint: .isDirectory)
  }

  /// Asked from the account, because the sandbox has a home of its own.
  private static var home: URL? {
    getpwuid(getuid()).map {
      URL(filePath: String(cString: $0.pointee.pw_dir), directoryHint: .isDirectory)
    }
  }

  public static func read(_ folder: URL, source: BrowserImportSource) throws
    -> [BrowserProfileFolder]
  {
    try checkAccess(to: folder)
    let profiles =
      switch source {
      case .firefox: firefoxProfiles(in: folder)
      case .chrome, .edge, .brave: chromiumProfiles(in: folder)
      case .arc, .safari: [BrowserProfileFolder]()
      }
    guard !profiles.isEmpty else { throw BrowserImport.ImportError.unsupported }
    return profiles
  }

  /// macOS does not ask the person. It refuses, and a switch appears in System Settings.
  private static func checkAccess(to folder: URL) throws {
    guard let directory = opendir(folder.path) else {
      throw BrowserImport.ImportError(openingFailedWith: errno)
    }
    closedir(directory)
  }

  // MARK: - Chrome and its relatives

  private static let firstChromiumProfile = "Default"
  private static let otherChromiumProfile = "Profile "
  private static let chromiumProfilesOfNobody: Set<String> = ["Guest Profile", "System Profile"]

  private static func chromiumProfiles(in folder: URL) -> [BrowserProfileFolder] {
    let state = try? JSONSerialization.jsonObject(
      with: BrowserImportFileReader.read(folder.appending(path: "Local State")))
    let known = (state as? [String: Any])?["profile"] as? [String: Any]
    let listed = known?["info_cache"] as? [String: Any]
    let ids = (listed.map { Array($0.keys) } ?? chromiumFolders(in: folder))
      .filter { !chromiumProfilesOfNobody.contains($0) }
    let order = known?["profiles_order"] as? [String] ?? []
    return ids.sorted { place(of: $0, in: order) < place(of: $1, in: order) }
      .compactMap { id in
        let details = listed?[id] as? [String: Any]
        guard details?["is_ephemeral"] as? Bool != true else { return nil }
        // "Your Chrome" or "Person 1" says nothing as long as there is no other profile.
        let isUnnamed = ids.count == 1 && details?["is_using_default_name"] as? Bool == true
        return profile(at: id, name: isUnnamed ? nil : details?["name"] as? String, in: folder)
      }
  }

  /// Without the list, the folders have the names that the browser gives them.
  private static func chromiumFolders(in folder: URL) -> [String] {
    let files = FileManager.default
    guard let names = try? files.contentsOfDirectory(atPath: folder.path) else { return [] }
    return names.filter {
      $0 == firstChromiumProfile || Int($0.dropPrefix(otherChromiumProfile) ?? "") != nil
    }
  }

  /// The order that the person gave, then the first profile, then the others by their number.
  private static func place(of id: String, in order: [String]) -> (Int, Int, String) {
    let number = id == firstChromiumProfile ? 0 : Int(id.dropPrefix(otherChromiumProfile) ?? "")
    return (order.firstIndex(of: id) ?? order.count, number ?? .max, id)
  }

  // MARK: - Firefox

  /// Firefox gives these names itself, one for each edition.
  private static let firefoxOwnNames: Set<String> = [
    "default", "default-release", "default-esr", "default-beta", "default-nightly",
    "dev-edition-default",
  ]

  private static func firefoxProfiles(in folder: URL) -> [BrowserProfileFolder] {
    guard let data = try? BrowserImportFileReader.read(folder.appending(path: "profiles.ini"))
    else { return [] }
    let sections = iniSections(String(decoding: data, as: UTF8.self))
    let defaults = Set(
      sections.filter { $0.name.hasPrefix("Install") }.map { $0.values["Default"] })
    let listed = sections.filter { $0.name.hasPrefix("Profile") }.map(\.values)
    let sorted =
      listed.filter { defaults.contains($0["Path"]) }
      + listed.filter { !defaults.contains($0["Path"]) }
    var known: Set<String> = []
    return sorted.flatMap { profile -> [(path: String, name: String?)] in
      let group = profile["StoreID"].map { firefoxGroup($0, in: folder) } ?? []
      // A profile elsewhere on the disk is left out, because this file must not lead anywhere.
      let own = profile["IsRelative"] == "1" ? profile["Path"] : nil
      guard let own, !group.contains(where: { $0.path == own }) else { return group }
      let name = profile["Name"].flatMap { firefoxOwnNames.contains($0) ? nil : $0 }
      return [(own, name)] + group
    }.compactMap { path, name in
      known.insert(path).inserted ? self.profile(at: path, name: name, in: folder) : nil
    }
  }

  /// The newer profiles, which a person makes in the menu of Firefox, are in a database.
  private static func firefoxGroup(_ id: String, in folder: URL) -> [(path: String, name: String?)]
  {
    guard isPlainName(id) else { return [] }
    let database = folder.appending(path: "Profile Groups/\(id).sqlite")
    let query = "SELECT path, name FROM Profiles ORDER BY id"
    guard let rows = try? BrowserImportSQLite.rows(at: database, query: query) else { return [] }
    return rows.compactMap { row in
      row["path"]?.string.map { ($0, row["name"]?.string) }
    }
  }

  private static func iniSections(_ text: String) -> [(name: String, values: [String: String])] {
    var sections: [(name: String, values: [String: String])] = []
    for line in text.split(whereSeparator: \.isNewline) {
      let line = line.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("["), line.hasSuffix("]") {
        sections.append((String(line.dropFirst().dropLast()), [:]))
      } else if !sections.isEmpty, let sign = line.firstIndex(of: "=") {
        let value = String(line[line.index(after: sign)...])
        sections[sections.count - 1].values[String(line[..<sign])] = value
      }
    }
    return sections
  }

  // MARK: - Both

  /// Only real folders inside the data folder of the browser. Links are not followed.
  private static func profile(at path: String, name: String?, in folder: URL)
    -> BrowserProfileFolder?
  {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard let id = parts.last, parts.allSatisfy(isPlainName) else { return nil }
    var url = folder
    for part in parts {
      url.append(path: part, directoryHint: .isDirectory)
      var info = stat()
      guard lstat(url.path, &info) == 0,
        info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
      else { return nil }
    }
    return BrowserProfileFolder(id: id, name: ImportedSidebarIntake.cleanName(name), url: url)
  }

  private static func isPlainName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
  }
}

extension String {
  fileprivate func dropPrefix(_ prefix: String) -> Substring? {
    hasPrefix(prefix) ? dropFirst(prefix.count) : nil
  }
}
