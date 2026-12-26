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
    self.homeDirectory = Self.canonical(homeDirectory.path)
    self.persistsConfirmations = persistsConfirmations
  }

  var roots: [String] { (defaults.stringArray(forKey: Self.defaultsKey) ?? []) + sessionRoots }

  /// The canonical path when it is a file inside a confirmed root, otherwise nil.
  func confirmedPath(for location: InspectorSourceLocation) -> String? {
    let path = Self.canonical(location.path)
    return roots.contains { Self.contains(root: $0, path: path) } ? path : nil
  }

  /// Remembers a folder the user picked. It must be a real folder that contains the file and that
  /// can plausibly be one project (see `isProjectFolder`). Private windows keep the confirmation in
  /// memory only, so it leaves no trace in the app's preferences.
  @discardableResult
  mutating func confirm(_ folder: URL, containing location: InspectorSourceLocation) -> Bool {
    let root = Self.canonical(folder.path)
    guard Self.contains(root: root, path: Self.canonical(location.path)) else { return false }
    return trust(folder)
  }

  /// Remembers a folder that the user picked without a file, in Settings.
  @discardableResult
  mutating func trust(_ folder: URL) -> Bool {
    let root = Self.canonical(folder.path)
    var isDirectory: ObjCBool = false
    guard Self.isProjectFolder(root, homeDirectory: homeDirectory),
      FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { return false }
    guard !roots.contains(root) else { return true }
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
    guard root.split(separator: "/").count >= 2, root != home, !contains(root: root, path: home)
    else { return false }
    let broad = ["/private/tmp", "/private/var", "/Users/Shared"]
    let protected = [
      "/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private/etc",
      home + "/Library",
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

  /// Resolves symlinks and dot segments so a link inside a root cannot lead outside it.
  static func canonical(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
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
