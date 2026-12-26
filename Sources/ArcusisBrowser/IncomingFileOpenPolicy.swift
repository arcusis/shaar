// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Darwin
import Foundation

enum IncomingFileOpenPolicy {
  static let maximumFiles = 64

  static func fileURLs(from descriptor: NSAppleEventDescriptor?) -> [URL] {
    guard let descriptor else { return [] }
    if descriptor.numberOfItems == 0 {
      return descriptor.fileURLValue.flatMap(readableFileURL).map { [$0] } ?? []
    }
    let count = min(descriptor.numberOfItems, maximumFiles)
    return (1...count).compactMap { descriptor.atIndex($0)?.fileURLValue }
      .compactMap(readableFileURL)
  }

  static func readableFileURLs(from urlStrings: [String]) -> [URL] {
    urlStrings.prefix(maximumFiles)
      .compactMap { URL(string: $0) }
      .compactMap(readableFileURL)
  }

  /// Resolves regular-file readability off the main actor so filesystem I/O never blocks UI.
  static func resolveReadableFileURLs(from urlStrings: [String]) async -> [URL] {
    let candidates = Array(urlStrings.prefix(maximumFiles))
    return await Task.detached(priority: .userInitiated) {
      readableFileURLs(from: candidates)
    }.value
  }

  static func readableFileURL(_ url: URL) -> URL? {
    guard NavigationInput.isLocalFileURL(url) else { return nil }
    // stat follows symlinks without replacing the Powerbox URL needed for bookmarking.
    let readable = url.withUnsafeFileSystemRepresentation { path in
      guard let path else { return false }
      var info = stat()
      return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
        && access(path, R_OK) == 0
    }
    return readable ? url : nil
  }
}
