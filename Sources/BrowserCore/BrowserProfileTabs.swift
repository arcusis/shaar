// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Finds the tabs in the folder of a profile of another browser.
enum BrowserProfileTabs {
  /// Firefox writes the first file when it quits and removes it when it starts. The others are from
  /// the time in which it runs, the newest first.
  private static let firefoxFiles = [
    "sessionstore.jsonlz4", "sessionstore-backups/recovery.jsonlz4",
    "sessionstore-backups/recovery.baklz4", "sessionstore-backups/previous.jsonlz4",
  ]

  /// Nil when the browser keeps no file of its tabs that can be read.
  static func read(profileAt folder: URL, source: BrowserImportSource) -> ForeignTabs? {
    switch source {
    case .firefox:
      firstWithTabs(firefoxFiles.map { folder.appending(path: $0) }, FirefoxSessionReader.read)
    case .chrome, .edge, .brave:
      firstWithTabs(chromiumSessions(in: folder), ChromiumSessionReader.read)
        ?? chromiumPinnedTabs(in: folder)
    case .arc, .safari: nil
    }
  }

  /// A browser that has just started has a new file without web pages. Then the one before counts.
  private static func firstWithTabs(_ files: [URL], _ read: (Data) throws -> ForeignTabs)
    -> ForeignTabs?
  {
    var empty: ForeignTabs?
    for file in files {
      guard let session = try? read(BrowserImportFileReader.read(file)) else { continue }
      if session.tabs.contains(where: \.isWebPage) { return session }
      empty = ForeignTabs()
    }
    return empty
  }

  /// The newest first. The name ends with the time at which the file was begun.
  private static func chromiumSessions(in folder: URL) -> [URL] {
    let sessions = folder.appending(path: "Sessions")
    let names = (try? FileManager.default.contentsOfDirectory(atPath: sessions.path)) ?? []
    let dated = names.compactMap { name -> (name: String, time: Int64)? in
      let parts = name.split(separator: "_")
      guard parts.count == 2, parts[0] == "Session", let time = Int64(parts[1]) else { return nil }
      return (name, time)
    }
    return dated.sorted { $0.time > $1.time }.map { sessions.appending(path: $0.name) }
  }

  /// The settings of the profile hold the addresses of the pinned tabs, without their names.
  private static func chromiumPinnedTabs(in folder: URL) -> ForeignTabs? {
    guard let data = try? BrowserImportFileReader.read(folder.appending(path: "Preferences")),
      let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let pinned = settings["pinned_tabs"] as? [Any]
    else { return nil }
    let tabs = pinned.compactMap { tab in
      ((tab as? [String: Any])?["url"] as? String).map {
        ForeignTabs.Tab(address: $0, isPinned: true)
      }
    }
    return tabs.isEmpty ? nil : ForeignTabs(tabs: tabs)
  }
}
