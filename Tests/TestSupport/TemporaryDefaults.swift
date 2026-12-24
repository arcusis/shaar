// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Runs `body` with settings of its own and the name of their domain, and leaves nothing on the disk.
///
/// The name is a path in a temporary folder. For an ordinary name macOS keeps a file in the Preferences folder:
/// it writes an empty one some seconds after `removePersistentDomain`, also when the test has deleted the file.
public func withTemporaryDefaults<Result>(
  _ body: (_ defaults: UserDefaults, _ domain: String) throws -> Result
) throws -> Result {
  let folder = FileManager.default.temporaryDirectory
    .appending(path: "shaar-test-settings-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let domain = folder.appending(path: "settings").path
  guard let defaults = UserDefaults(suiteName: domain) else { throw CocoaError(.fileNoSuchFile) }
  defer { defaults.removePersistentDomain(forName: domain) }
  return try body(defaults, domain)
}
