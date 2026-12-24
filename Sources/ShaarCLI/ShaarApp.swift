// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol

/// The app that this tool is part of, as far as the tool needs it while the app does not run.
struct ShaarApp: Sendable {
  /// Whether the switch in Settings is on.
  let letsAgentsIn: @Sendable () -> Bool
  /// Asks macOS to open the app in the background. However many ask at once, one copy starts.
  let open: @Sendable () -> Bool
}

extension ShaarApp {
  /// `nil` for the tool of a build without an app around it.
  init?(_ app: Bundle) {
    guard let identifier = app.bundleIdentifier else { return nil }
    let place = app.bundlePath
    letsAgentsIn = {
      // An MCP server lives for hours, and the user can change the switch meanwhile.
      CFPreferencesAppSynchronize(identifier as CFString)
      let setting = CFPreferencesCopyAppValue(
        AgentStart.setting as CFString, identifier as CFString)
      return setting as? Bool ?? false
    }
    open = {
      let process = Process()
      process.executableURL = URL(filePath: "/usr/bin/open")
      process.arguments = ["-g", place, "--args", AgentStart.argument]
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      do { try process.run() } catch { return false }
      process.waitUntilExit()
      return process.terminationStatus == 0
    }
  }
}
