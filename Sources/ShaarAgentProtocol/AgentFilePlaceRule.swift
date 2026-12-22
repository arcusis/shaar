// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation

/// Which places on the disk an agent may upload a file from or write a new file to.
///
/// The rule only looks at a path. It never touches the disk, so its answer does not say whether a
/// file exists. The caller asks twice: with the path it was given, before it touches the disk, and
/// with the path the system reports for the opened file (`realPath(of:)`), so that a link swapped in
/// between does not help.
///
/// Everything is refused when the home folder of the account is not known.
///
/// The app decides. The command line tool uses the same rule only to answer early.
public struct AgentFilePlaceRule: Sendable {
  public enum Use: CaseIterable, Sendable {
    case upload
    case write
  }

  /// The rule for the account this process runs in. It does not read the environment.
  public static let currentUser = AgentFilePlaceRule(
    homeFolder: accountHomeFolder() ?? "", temporaryFolder: userTemporaryFolder() ?? "")

  /// Everything else in `~/Library` belongs to apps: their data, settings and passwords.
  private static let cloudFolders: Set<String> = ["mobile documents", "cloudstorage"]

  /// The folders at the top of the disk that hold files of people. All others are of the system.
  private static let foldersOfPeople: Set<String> = ["users", "volumes", "tmp"]

  private static let endingsOfKeyFiles = [
    ".pem", ".key", ".p12", ".pfx", ".kdbx", ".keychain-db", ".mobileprovision", ".p8", ".ppk",
    ".jks", ".keystore", ".keychain", ".kdb", ".ovpn", ".gpg", ".1pux", ".env",
  ]
  private static let beginningsOfKeyFiles = ["id_rsa", "id_ed25519", "id_ecdsa"]

  private let homeFolders: [[String]]
  private let temporaryFolder: [String]

  public init(homeFolder: String, temporaryFolder: String) {
    let folders = [homeFolder, Self.withoutLinks(homeFolder)].map(Self.parts(of:))
    self.homeFolders = folders.filter { !$0.isEmpty }
    self.temporaryFolder = Self.parts(of: temporaryFolder)
  }

  /// What the caller is told. It does not say whether the file exists.
  public static func refusal(of use: Use) -> String {
    switch use {
    case .upload:
      "Files from this place cannot be uploaded: hidden files, keys, app data and system files are refused."
    case .write:
      "Files cannot be saved in this place: hidden folders, app data and system folders are refused."
    }
  }

  public func refuses(_ path: String, for use: Use) -> Bool {
    let parts = Self.parts(of: path)
    guard path.hasPrefix("/"), !homeFolders.isEmpty, let name = parts.last else { return true }
    if parts.contains(where: { $0.utf8.first == UInt8(ascii: ".") }) { return true }
    if use == .upload, Self.isKeyFile(name) { return true }
    let insideHome = homeFolders.compactMap { Self.rest(of: parts, below: $0) }
    guard insideHome.isEmpty else {
      return insideHome.contains { Self.refusesInHome($0, for: use) }
    }
    if parts.first == "users", Self.refusesInHome(Array(parts.dropFirst(2)), for: use) {
      return true
    }
    return !isOpenOutsideHome(parts)
  }

  /// The path of an opened file or folder as the system knows it, with every link resolved.
  public static func realPath(of descriptor: Int32) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard Darwin.fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
    let path = text(in: buffer)
    return path.isEmpty ? nil : path
  }

  private static func isKeyFile(_ name: String) -> Bool {
    endingsOfKeyFiles.contains(where: name.hasSuffix)
      || beginningsOfKeyFiles.contains(where: name.hasPrefix)
  }

  private static func refusesInHome(_ parts: [String], for use: Use) -> Bool {
    switch parts.first {
    case "library": parts.count < 3 || !cloudFolders.contains(parts[1])
    case "applications": use == .write
    default: false
    }
  }

  private func isOpenOutsideHome(_ parts: [String]) -> Bool {
    Self.rest(of: parts, below: temporaryFolder) != nil
      || (parts.count > 1 && Self.foldersOfPeople.contains(parts[0]))
  }

  /// The parts of a path in one spelling: the disk makes no difference between upper and lower case
  /// or between Unicode forms, and `/etc`, `/var` and `/tmp` are links into `/private`. Split by
  /// bytes, because an accent right after a slash would hide the slash from a split by characters.
  private static func parts(of path: String) -> [String] {
    let parts = path.precomposedStringWithCanonicalMapping
      .folding(options: .caseInsensitive, locale: nil)
      .precomposedStringWithCanonicalMapping
      .utf8.split(separator: UInt8(ascii: "/")).map { String(Substring($0)) }
      .filter { $0 != "." }
    return parts.first == "private" ? Array(parts.dropFirst()) : parts
  }

  private static func rest(of parts: [String], below folder: [String]) -> [String]? {
    guard !folder.isEmpty, parts.count > folder.count, parts.starts(with: folder) else {
      return nil
    }
    return Array(parts.dropFirst(folder.count))
  }

  private static func withoutLinks(_ path: String) -> String {
    guard let resolved = Darwin.realpath(path, nil) else { return path }
    defer { Darwin.free(resolved) }
    return String(cString: resolved)
  }

  private static func accountHomeFolder() -> String? {
    var buffer = [CChar](repeating: 0, count: 65_536)
    var entry = passwd()
    var found: UnsafeMutablePointer<passwd>?
    return buffer.withUnsafeMutableBufferPointer { memory in
      let status = Darwin.getpwuid_r(
        Darwin.getuid(), &entry, memory.baseAddress, memory.count, &found)
      guard status == 0, found != nil, let folder = entry.pw_dir else { return nil }
      return String(cString: folder)
    }
  }

  private static func userTemporaryFolder() -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { return nil }
    return text(in: buffer)
  }

  private static func text(in buffer: [CChar]) -> String {
    String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
  }
}
