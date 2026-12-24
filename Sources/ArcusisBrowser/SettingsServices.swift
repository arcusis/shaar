// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import Foundation

@MainActor
enum BrowserSettingsAppearance {
  /// Needs the application object, which the Chromium runtime creates.
  static func apply(_ value: String) {
    guard let app = NSApp else { return }
    switch value {
    case "light": app.appearance = NSAppearance(named: .aqua)
    case "dark": app.appearance = NSAppearance(named: .darkAqua)
    default: app.appearance = nil
    }
  }
}

@MainActor
enum SettingsHistory {
  /// From `start` until now, or everything without one.
  static func clear(
    runtime: ARCChromiumRuntime, profileID: UUID, since start: Date? = nil
  ) async throws {
    if let start {
      try await runtime.clearHistory(forProfileID: profileID.uuidString, since: start)
    } else if runtime.clearsWholeHistory {
      try await runtime.clearHistory(forProfileID: profileID.uuidString)
    } else {
      try await clearPageByPage(runtime: runtime, profileID: profileID)
    }
  }

  /// An engine before 71 deletes web addresses only. If anything else remains, the history is not clear.
  private static func clearPageByPage(runtime: ARCChromiumRuntime, profileID: UUID) async throws {
    var previous: Set<String>?
    while true {
      let rows = try await runtime.history(forProfileID: profileID.uuidString, limit: 500)
      guard !rows.isEmpty else { return }
      let addresses = try rows.map { row -> String in
        guard let address = row["u"] as? String, !address.isEmpty else {
          throw CocoaError(.coderInvalidValue)
        }
        return address
      }
      let batch = Set(
        addresses.filter { ["http", "https"].contains(URL(string: $0)?.scheme?.lowercased()) })
      guard !batch.isEmpty, batch != previous else { throw CocoaError(.fileWriteUnknown) }
      previous = batch
      for url in batch {
        try await runtime.deleteHistoryURL(url, profileID: profileID.uuidString)
      }
    }
  }
}
