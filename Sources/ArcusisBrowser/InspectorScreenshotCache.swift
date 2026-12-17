// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

struct InspectorScreenshotCache {
  let directory: URL
  init(directory: URL = InspectorScreenshotCache.defaultDirectory) {
    self.directory = directory
  }

  static var defaultDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser.appending(
      path: "Library/Caches/\(ProductIdentity.cacheFolderName)/Inspector",
      directoryHint: .isDirectory)
  }

  func save(_ png: Data, tag: String, now: Date = .now) throws -> URL {
    let manager = FileManager.default
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let directoryValues = try directory.resourceValues(forKeys: [
      .isDirectoryKey, .isSymbolicLinkKey,
    ])
    guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
      throw CocoaError(.fileWriteNoPermission)
    }
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    try removeScreenshots(modifiedBefore: now.addingTimeInterval(-7 * 24 * 60 * 60))
    let safeTag = String(
      tag.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.prefix(32)
    )
    let name =
      "\(Int64(now.timeIntervalSince1970 * 1_000_000))-\(safeTag.isEmpty ? "element" : safeTag).png"
    let file = directory.appending(path: name)
    try png.write(to: file, options: .atomic)
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    return file
  }

  static let purgeVersionKey = "inspectorScreenshotCachePurgeVersion"
  static let purgeVersion = 1

  /// Removes every cached screenshot once per purge version. Earlier builds cached screenshots of
  /// private-window pages, and on disk they cannot be told apart from the others.
  func purgeLegacyScreenshotsOnce(defaults: UserDefaults = .standard) {
    guard defaults.integer(forKey: Self.purgeVersionKey) < Self.purgeVersion else { return }
    do {
      try removeScreenshots(modifiedBefore: .distantFuture)
      defaults.set(Self.purgeVersion, forKey: Self.purgeVersionKey)
    } catch {}
  }

  /// Deletes cached screenshots older than `cutoff`. Only regular files that match the cache's
  /// own naming are touched, never symlinks or other files a user put there.
  private func removeScreenshots(modifiedBefore cutoff: Date) throws {
    let manager = FileManager.default
    guard manager.fileExists(atPath: directory.path) else { return }
    let keys: [URLResourceKey] = [
      .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
    ]
    for file in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
    where file.lastPathComponent.range(
      of: #"^[0-9]+-[a-z0-9-]+\.png$"#, options: .regularExpression) != nil
    {
      let values = try file.resourceValues(forKeys: Set(keys))
      if values.isRegularFile == true, values.isSymbolicLink != true,
        let date = values.contentModificationDate, date < cutoff
      {
        try manager.removeItem(at: file)
      }
    }
  }
}
