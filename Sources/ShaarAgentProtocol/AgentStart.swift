// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What the app and its tool agree on, so that the tool can open the app for an agent.
public enum AgentStart {
  /// Shaar then starts without its animation and sound, and behind the other programs.
  public static let argument = "--opened-for-agent"
  /// The setting of the app that lets agents in. It is off when it was never set.
  public static let setting = "AIControlIsOn"
  /// When the user quit the app while an agent worked in it. Gone once the app runs again.
  public static let quit = "AIControlQuitAt"
  /// When the app ended to install an update. Gone once the app runs again.
  public static let update = "AIControlUpdateAt"

  /// For ten minutes such a quit holds, and no agent opens the app again.
  public static func isLeftClosed(since quit: Date?) -> Bool { isIn(600, since: quit) }

  /// After an update the app starts by itself. Who opens it meanwhile may start the old version.
  public static func comesBack(since update: Date?) -> Bool { isIn(45, since: update) }

  /// A start in the future counts as none, because the clock was changed meanwhile.
  private static func isIn(_ seconds: TimeInterval, since start: Date?) -> Bool {
    start.map { (0..<seconds).contains(-$0.timeIntervalSinceNow) } ?? false
  }
}
