// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// How a build reaches users. Package.swift sets `SHAAR_APPSTORE` when the build environment
/// has `SHAAR_DISTRIBUTION=appstore`; every other build is the Developer ID build.
public enum DistributionChannel: String, CaseIterable, Sendable {
  case developerID = "developerid"
  case appStore = "appstore"

  /// The channel this binary was compiled for.
  public static var current: DistributionChannel {
    #if SHAAR_APPSTORE
      .appStore
    #else
      .developerID
    #endif
  }

  /// The Mac App Store forbids self-updating apps, so only Developer ID builds ship an updater
  /// and any update surface.
  public var includesUpdater: Bool { self == .developerID }

  /// The Mac App Store sandbox forbids shipping an external CLI binary and local CLI/MCP
  /// Unix-domain socket control server, so only Developer ID builds include AI agent control,
  /// its Settings pane, and the `shaar` CLI.
  public var includesAIControl: Bool { self == .developerID }
}
