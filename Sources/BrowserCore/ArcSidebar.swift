// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Finds and reads what Arc leaves on a Mac: its sidebar file, or the list from Export Data.
public enum ArcSidebar {
  public static let fileName = "StorableSidebar.json"
  /// Arc's first profile, in the folder that every engine of this kind gives it.
  public static let firstProfileID = "Default"

  /// Where Arc keeps its data. Asked from the account, because the sandbox has a home of its own.
  public static var usualFolder: URL {
    let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
    return URL(filePath: home, directoryHint: .isDirectory)
      .appending(path: "Library/Application Support/Arc", directoryHint: .isDirectory)
  }

  private static let localStatePath = "User Data/Local State"
  private static let exportExtensions: Set<String> = ["md", "markdown", "txt"]

  /// `url` is the folder of Arc, the sidebar file in it, or an exported list.
  public static func read(_ url: URL) throws -> ImportedSidebar {
    if exportExtensions.contains(url.pathExtension.lowercased()) {
      return try ArcExportReader.read(BrowserImportFileReader.read(url))
    }
    let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    let folder = isDirectory ? url : url.deletingLastPathComponent()
    let file = isDirectory ? url.appending(path: fileName) : url
    let data = try BrowserImportFileReader.read(file)
    let localState = try? BrowserImportFileReader.read(folder.appending(path: localStatePath))
    return try ArcSidebarReader.read(
      data, profileNames: localState.map(ArcSidebarReader.profileNames) ?? [:])
  }

  /// Reads without blocking the caller's actor.
  public static func readOffMain(_ url: URL) async throws -> ImportedSidebar {
    try await BrowserImport.performOffMain { try read(url) }
  }
}
