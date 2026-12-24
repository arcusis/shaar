// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What the app and its tool agree on, so that the tool can open the app for an agent.
public enum AgentStart {
  /// Shaar then starts without its animation and sound, and behind the other programs.
  public static let argument = "--opened-for-agent"
  /// The setting of the app that lets agents in. It is off when it was never set.
  public static let setting = "AIControlIsOn"
}
