// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Where a copy of the app is.
package enum AppPlace {
  /// macOS starts an app that was just downloaded from a copy that it deletes later. A disk image
  /// and a temporary folder do not stay either.
  package static func isPassing(_ place: URL) -> Bool {
    let paths = [place.standardizedFileURL.path, place.resolvingSymlinksInPath().path].map {
      ($0.hasPrefix("/private/") ? String($0.dropFirst("/private".count)) : $0).lowercased()
    }
    let beginnings = ["/volumes/", "/tmp/", "/var/tmp/", "/var/folders/"]
    return paths.contains { path in
      path.contains("/apptranslocation/") || beginnings.contains(where: path.hasPrefix)
    }
  }
}
