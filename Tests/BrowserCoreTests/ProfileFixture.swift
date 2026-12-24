// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A folder that goes away with the test.
final class ProfileFixture {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory.appending(
      path: "profile-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(at: url) }

  func write(_ data: Data, to path: String) throws {
    let file = url.appending(path: path)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: file)
  }

  func makeFolders(_ paths: String...) throws {
    for path in paths {
      try FileManager.default.createDirectory(
        at: url.appending(path: path), withIntermediateDirectories: true)
    }
  }
}
