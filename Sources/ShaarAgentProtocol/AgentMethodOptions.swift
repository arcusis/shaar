// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

extension AgentMethod {
  /// The options Shaar reads for this method, by their names in the message. The command line tool
  /// and the MCP server offer exactly these. Shaar refuses any other, because an option that does
  /// nothing looks to the agent like one that worked.
  public var options: Set<String> {
    switch self {
    case .status, .profiles, .windowsList: []
    case .tabs: ["windowId", "agentOwnedOnly"]
    case .windowsCreate: ["url"]
    case .windowsFocus, .windowsClose: ["windowId"]
    case .open: ["url", "tabId", "newTab"]
    case .snapshot: ["tabId", "maxBytes", "includeIframes"]
    case .click: ["tabId", "ref", "snapshotGen"]
    case .fill: ["tabId", "ref", "snapshotGen", "value"]
    case .press: ["tabId", "ref", "snapshotGen", "key", "modifiers"]
    case .scroll: ["tabId", "ref", "snapshotGen", "direction", "amountPx"]
    case .wait: ["tabId", "selector", "text", "url", "loadState", "timeoutMs"]
    case .upload: ["tabId", "ref", "snapshotGen", "paths"]
    case .screenshot: ["tabId", "fullPage"]
    case .downloadsList: ["limit"]
    case .downloadGet: ["downloadId", "saveAs"]
    case .downloadWait: ["saveAs", "timeoutMs"]
    case .closeTab: ["tabId", "force"]
    }
  }

  /// With this option every method fails instead of asking the user.
  public static let noPromptOption = "noPrompt"

  /// The longest time Shaar waits for a page or a download, in milliseconds.
  public static let longestWaitMilliseconds = 120_000
}

extension AgentRPCRequest {
  /// The name of an option that Shaar does not read for this method, if there is one.
  public var unknownOption: String? {
    params.keys.filter { !method.options.contains($0) && $0 != AgentMethod.noPromptOption }.min()
  }
}
