// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// The ordinary downloads that run or pause now. A download goes on after its last window closed, so
/// the lists of the windows do not know all of them.
struct RunningDownloads {
  private var ids: [UUID: Set<String>] = [:]

  mutating func changed(_ record: [String: Any], profile: String) {
    guard let profile = UUID(uuidString: profile), let id = record["id"] as? String else { return }
    if record["state"] as? String == DownloadState.downloading.rawValue {
      ids[profile, default: []].insert(id)
    } else {
      ids[profile]?.remove(id)
    }
  }

  mutating func removed(_ id: String, profile: String) {
    guard let profile = UUID(uuidString: profile) else { return }
    ids[profile]?.remove(id)
  }

  /// The whole list of a profile.
  mutating func restored(_ rows: [[String: Any]], profile: String) {
    guard let key = UUID(uuidString: profile) else { return }
    ids[key] = nil
    for row in rows { changed(row, profile: profile) }
  }

  /// The engine says nothing more about the downloads of a deleted profile.
  func count(in profiles: some Sequence<UUID>) -> Int {
    profiles.reduce(0) { $0 + (ids[$1]?.count ?? 0) }
  }
}
