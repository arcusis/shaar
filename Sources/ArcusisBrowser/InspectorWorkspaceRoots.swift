// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation

/// Folders the user confirmed as a project workspace. Open source only hands paths under one of
/// them to an editor, because a page chooses the path through its DOM attributes.
struct InspectorWorkspaceRoots {
  static let defaultsKey = "inspectorSourceWorkspaceRoots"
  static let maximumRoots = 32

  private let defaults: UserDefaults
  private let homeDirectory: String
  private let persistsConfirmations: Bool
  /// Folders confirmed in a private window. They last only as long as the window's Inspector.
  private var sessionRoots: [String] = []

  init(
    defaults: UserDefaults = .standard,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    persistsConfirmations: Bool = true
  ) {
    self.defaults = defaults
    self.homeDirectory = Self.canonical(homeDirectory.path) ?? homeDirectory.path
    self.persistsConfirmations = persistsConfirmations
  }

  var roots: [String] { (defaults.stringArray(forKey: Self.defaultsKey) ?? []) + sessionRoots }

  /// The canonical path when it is a file inside a confirmed root, otherwise nil.
  func confirmedPath(for location: InspectorSourceLocation) -> String? {
    guard let path = Self.sourcePath(location.path) else { return nil }
    for root in roots {
      if Self.contains(root: root, path: path) { return path }
      if let prefix = path.range(of: root + "/", options: [.anchored, .caseInsensitive]),
        Self.matches(root, actual: String(path[prefix].dropLast()))
      {
        return path
      }
    }
    return nil
  }

  /// Remembers a folder the user picked. It must be a real folder that contains the file and that
  /// can plausibly be one project (see `isProjectFolder`). Private windows keep the confirmation in
  /// memory only, so it leaves no trace in the app's preferences.
  @discardableResult
  mutating func confirm(_ folder: URL, containing location: InspectorSourceLocation) -> Bool {
    guard let root = Self.canonical(folder.path),
      let path = Self.sourcePath(location.path),
      Self.contains(root: root, path: path)
    else { return false }
    return trust(folder)
  }

  /// Remembers a folder that the user picked without a file, in Settings.
  @discardableResult
  mutating func trust(_ folder: URL) -> Bool {
    var isDirectory: ObjCBool = false
    guard let root = Self.canonical(folder.path),
      Self.isProjectFolder(root, homeDirectory: homeDirectory),
      FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { return false }
    guard !roots.contains(where: { Self.matches($0, actual: root) }) else { return true }
    if persistsConfirmations {
      let saved = defaults.stringArray(forKey: Self.defaultsKey) ?? []
      defaults.set(Array((saved + [root]).suffix(Self.maximumRoots)), forKey: Self.defaultsKey)
    } else {
      sessionRoots = Array((sessionRoots + [root]).suffix(Self.maximumRoots))
    }
    return true
  }

  /// Forgets a saved folder. From then on a file in it needs a new confirmation.
  func forget(_ root: String) {
    let saved = defaults.stringArray(forKey: Self.defaultsKey) ?? []
    defaults.set(saved.filter { $0 != root }, forKey: Self.defaultsKey)
  }

  /// Rejects folders that would approve far more than one project: the filesystem root and
  /// top-level folders, the home folder and its ancestors, shared temporary and system folders,
  /// the user's Library, and hidden folders directly in home such as `~/.ssh`.
  static func isProjectFolder(_ root: String, homeDirectory home: String) -> Bool {
    // Be conservative when denying broad folders, even for differently cased spellings.
    let root = root.lowercased()
    let home = home.lowercased()
    guard root.split(separator: "/").count >= 2, root != home, !contains(root: root, path: home)
    else { return false }
    let broad = ["/private/tmp", "/private/var", "/users/shared"]
    let protected = [
      "/system", "/library", "/applications", "/usr", "/bin", "/sbin", "/etc", "/private/etc",
      home + "/library",
    ]
    guard !broad.contains(root),
      !protected.contains(where: { root == $0 || contains(root: $0, path: root) })
    else { return false }
    if contains(root: home, path: root),
      root.dropFirst(home.count + 1).hasPrefix(".")
    {
      return false
    }
    return true
  }

  /// Ask the filesystem for the actual spelling, including on case-insensitive APFS. Comparing
  /// folded paths for access would also trust a distinct sibling on a case-sensitive volume.
  private static func canonical(_ path: String) -> String? {
    guard path.hasPrefix("/"), !path.contains("\0"), let resolved = realpath(path, nil) else {
      return nil
    }
    defer { free(resolved) }
    guard let actual = String(validatingCString: resolved) else { return nil }
    return URL(fileURLWithPath: actual).standardizedFileURL.path
  }

  /// A saved root can predate a case-only rename. Never follow a replacement symlink to
  /// another location, or merge two projects on a case-sensitive volume.
  private static func matches(_ root: String, actual: String) -> Bool {
    if root == actual { return true }
    guard root.caseInsensitiveCompare(actual) == .orderedSame, canonical(root) == actual else {
      return false
    }
    let url = URL(fileURLWithPath: root)
    let facts = try? url.resourceValues(forKeys: [
      .volumeSupportsCaseSensitiveNamesKey, .isSymbolicLinkKey,
    ])
    return facts?.volumeSupportsCaseSensitiveNames == false && facts?.isSymbolicLink == false
  }

  private static func sourcePath(_ path: String) -> String? {
    guard let resolved = canonical(path),
      (try? URL(fileURLWithPath: resolved).resourceValues(forKeys: [.isRegularFileKey]))?
        .isRegularFile == true
    else { return nil }
    return resolved
  }

  private static func contains(root: String, path: String) -> Bool {
    path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
  }
}

/// Asks the user to pick the project folder for a source file the page named.
enum InspectorWorkspacePrompt {
  @MainActor
  static func chooseFolder(for location: InspectorSourceLocation) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = false
    panel.directoryURL = URL(fileURLWithPath: location.path).deletingLastPathComponent()
    panel.title = InspectorL10n.string("Choose the project folder")
    panel.message =
      InspectorL10n.string("Open this file in your editor only if it belongs to your project.")
      + "\n" + location.path
    panel.prompt = InspectorL10n.string("Trust Folder")
    return panel.runModal() == .OK ? panel.url : nil
  }
}
