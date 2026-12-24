// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Settings of their own for one test. `remove()` leaves nothing on the disk.
///
/// The name is a path in a temporary folder. For an ordinary name macOS keeps a file in the Preferences folder:
/// it writes an empty one some seconds after `removePersistentDomain`, also when the test has deleted the file.
public struct TemporaryDefaults {
  public let defaults: UserDefaults
  public let domain: String
  private let folder: URL

  public init() throws {
    folder = FileManager.default.temporaryDirectory
      .appending(path: "shaar-test-settings-\(UUID().uuidString)")
    domain = folder.appending(path: "settings").path
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    guard let defaults = UserDefaults(suiteName: domain) else { throw CocoaError(.fileNoSuchFile) }
    self.defaults = defaults
  }

  public func remove() {
    defaults.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: folder)
  }
}

/// Runs `body` with `TemporaryDefaults` and removes them.
public func withTemporaryDefaults<Result>(
  _ body: (_ defaults: UserDefaults, _ domain: String) throws -> Result
) throws -> Result {
  let settings = try TemporaryDefaults()
  defer { settings.remove() }
  return try body(settings.defaults, settings.domain)
}
