// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Connects AI programs with Shaar.
enum AgentSetup {
  static func run(_ arguments: [String]) -> ShaarTool.Output {
    ShaarTool.Output(problem: "This is not built yet.", exitCode: 1)
  }

  /// The AI program that runs this tool, for the sign on the tab.
  static func programName(in environment: [String: String]) -> String? {
    environment["SHAAR_AGENT"] ?? (environment["CLAUDECODE"] == nil ? nil : "Claude Code")
  }
}
