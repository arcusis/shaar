// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// One tool that an AI program can call, and the method of the app behind it.
struct AgentMCPTool: Sendable {
  /// What the program is told about the effect of a tool. Shaar itself does not rely on it.
  enum Effect: Sendable {
    /// Closes, sends or changes something that cannot simply be undone.
    case destructive
    /// A second call with the same arguments changes nothing more.
    case repeatable
    /// Reaches a page and with it the internet.
    case reachesPages
  }

  let name: String
  let description: String
  let method: AgentMethod
  let effects: Set<Effect>
  let arguments: [String: AgentMCPArgument]
  let required: [String]
  let rules: [AgentMCPArgumentRule]

  init(
    _ name: String, _ method: AgentMethod, _ description: String, effects: Set<Effect> = [],
    arguments: [String: AgentMCPArgument] = [:], required: [String] = [],
    rules: [AgentMCPArgumentRule] = []
  ) {
    self.name = name
    self.method = method
    self.description = description
    self.effects = effects
    self.arguments =
      method.requiresProfile
      ? arguments.merging(["profile": Self.profile]) { $1 } : arguments
    self.required = required
    self.rules = rules
  }

  /// A tool that can save a file does more than read.
  var onlyReads: Bool {
    method.minimumLevel != .ask && method.minimumLevel != .full && arguments["saveAs"] == nil
  }

  static func named(_ name: String) -> AgentMCPTool? { all.first { $0.name == name } }
}

// MARK: - The form in which a program sees a tool

extension AgentMCPTool {
  struct Listing: Encodable, Sendable {
    struct Schema: Encodable, Sendable {
      let type = "object"
      let properties: [String: AgentMCPArgument]
      let required: [String]
      let additionalProperties = false
    }

    struct Annotations: Encodable, Sendable {
      let readOnlyHint: Bool
      let destructiveHint: Bool
      let idempotentHint: Bool
      let openWorldHint: Bool
    }

    let name: String
    let description: String
    let inputSchema: Schema
    let annotations: Annotations
  }

  /// With a pinned profile there is nothing to choose, so the argument is not offered.
  func listing(isPinned: Bool) -> Listing {
    Listing(
      name: name, description: description,
      inputSchema: .init(
        properties: isPinned ? arguments.filter { $0.key != "profile" } : arguments,
        required: required),
      annotations: .init(
        readOnlyHint: onlyReads, destructiveHint: effects.contains(.destructive),
        idempotentHint: onlyReads || effects.contains(.repeatable),
        openWorldHint: effects.contains(.reachesPages)))
  }
}

// MARK: - The tools

/// Every method of the app, with exactly the options in `AgentMethod.options`.
extension AgentMCPTool {
  static let all: [AgentMCPTool] = [
    AgentMCPTool("shaar_status", .status, "Say whether Shaar runs and can be controlled."),
    AgentMCPTool(
      "shaar_list_profiles", .profiles, "List the profiles that AI programs may use."),
    AgentMCPTool(
      "shaar_list_tabs", .tabs, "List the open tabs of a profile.",
      arguments: [
        "windowId": id("Only tabs of this window."),
        "agentOwnedOnly": .init(.flag, "Only tabs that an agent opened."),
      ]),
    AgentMCPTool(
      "shaar_list_windows", .windowsList, "List the open windows of a profile."),
    AgentMCPTool(
      "shaar_create_window", .windowsCreate, "Open a window for this agent.",
      effects: [.reachesPages], arguments: ["url": url("The http or https address to open in it.")]),
    AgentMCPTool(
      "shaar_focus_window", .windowsFocus,
      "Bring a window in front of the other windows of Shaar. The keyboard stays where it is.",
      effects: [.repeatable],
      arguments: ["windowId": windowID], required: ["windowId"]),
    AgentMCPTool(
      "shaar_close_window", .windowsClose, "Close a window.", effects: [.destructive],
      arguments: ["windowId": windowID], required: ["windowId"]),
    AgentMCPTool(
      "shaar_open", .open,
      "Open an address in the current tab of the agent, in the tab you name, or in a new tab.",
      effects: [.reachesPages],
      arguments: [
        "url": url("The http or https address to open."),
        "tabId": id("Open it in this tab."),
        "newTab": .init(.flag, "Open it in a new tab."),
      ], required: ["url"], rules: [.atMostOne(["tabId", "newTab"])]),
    AgentMCPTool(
      "shaar_snapshot", .snapshot,
      "Read a page as text. Every element you can act on has a ref, such as @e14.",
      effects: [.reachesPages],
      arguments: [
        "tabId": tabID,
        "maxBytes": .init(
          .number(1...Int64(AgentProtocolConstants.maxFrameBytes)), "Cut the text after this size."),
        "includeIframes": .init(
          .flag,
          "Also read the frames in the page. Frames of other sites are read as well, and those "
            + "sites count as read."),
      ], required: ["tabId"]),
    AgentMCPTool(
      "shaar_click", .click, "Click an element of the last snapshot.",
      effects: [.destructive, .reachesPages],
      arguments: ["tabId": tabID, "ref": ref, "snapshotGen": snapshotGeneration],
      required: ["tabId", "ref", "snapshotGen"]),
    AgentMCPTool(
      "shaar_fill", .fill, "Replace the text of a field. Password and payment fields are refused.",
      effects: [.reachesPages],
      arguments: [
        "tabId": tabID, "ref": ref, "snapshotGen": snapshotGeneration,
        "value": .init(
          .text(maxBytes: AgentParameterLimits.maxFillValueUTF8Bytes),
          "The new text. An empty one clears the field."),
      ], required: ["tabId", "ref", "snapshotGen", "value"]),
    AgentMCPTool(
      "shaar_press", .press,
      "Press a key, in an element of the last snapshot or where the focus is.",
      effects: [.destructive, .reachesPages],
      arguments: [
        "tabId": tabID, "ref": ref, "snapshotGen": snapshotGeneration,
        "key": .init(.line(maxBytes: 256), "The name of the key, such as Enter, Escape, Tab or a."),
        "modifiers": .init(
          .list(maxBytes: 16, of: ["shift", "control", "alt"]), "Keys to hold down."),
      ], required: ["tabId", "key"], rules: [.together(["ref", "snapshotGen"])]),
    AgentMCPTool(
      "shaar_scroll", .scroll, "Scroll a page, or bring an element of the last snapshot into view.",
      effects: [.reachesPages],
      arguments: [
        "tabId": tabID, "ref": ref, "snapshotGen": snapshotGeneration,
        "direction": .init(.choice(["up", "down", "left", "right"]), "Where to scroll."),
        "amountPx": .init(.number(1...100_000), "How far, with a direction. Usually 400."),
      ], required: ["tabId"],
      rules: [
        .exactlyOne(["direction", "ref"]), .together(["ref", "snapshotGen"]),
        .atMostOne(["amountPx", "ref"]),
      ]),
    AgentMCPTool(
      "shaar_wait", .wait, "Wait for one thing: an element, a text, an address or a loaded page.",
      effects: [.reachesPages],
      arguments: [
        "tabId": tabID,
        "selector": .init(.line(maxBytes: 4_096), "Wait for an element with this CSS selector."),
        "text": .init(.line(maxBytes: 4_096), "Wait until the page shows this text."),
        "url": url("Wait until the address contains this."),
        "loadState": .init(.choice(["complete"]), "Wait until the page is loaded."),
        "timeoutMs": timeout,
      ], required: ["tabId"], rules: [.exactlyOne(["selector", "text", "url", "loadState"])]),
    AgentMCPTool(
      "shaar_upload", .upload, "Put files of this Mac into a file field.",
      effects: [.destructive, .reachesPages],
      arguments: [
        "tabId": tabID, "ref": ref, "snapshotGen": snapshotGeneration,
        "paths": .init(.list(maxBytes: 4_096), "The full paths of the files."),
      ], required: ["tabId", "ref", "snapshotGen", "paths"]),
    AgentMCPTool(
      "shaar_screenshot", .screenshot, "Take a picture of a page.", effects: [.reachesPages],
      arguments: [
        "tabId": tabID, "fullPage": .init(.flag, "Also what is outside the visible part."),
      ], required: ["tabId"]),
    AgentMCPTool(
      "shaar_list_downloads", .downloadsList, "List the downloads of this agent.",
      arguments: ["limit": .init(.number(1...1_000), "At most this many.")]),
    AgentMCPTool(
      "shaar_get_download", .downloadGet, "Say how far one download is.",
      arguments: ["downloadId": id("The id of the download."), "saveAs": saveAs],
      required: ["downloadId"]),
    AgentMCPTool(
      "shaar_wait_download", .downloadWait, "Wait for the next download to finish.",
      effects: [.reachesPages],
      arguments: ["saveAs": saveAs, "timeoutMs": timeout]),
    AgentMCPTool(
      "shaar_close_tab", .closeTab, "Close a tab.", effects: [.destructive],
      arguments: [
        "tabId": tabID,
        "force": .init(.flag, "Ask the user to close a tab that is not from an agent."),
      ], required: ["tabId"]),
  ]

  private static let profile = id(
    "The profile to use: its id or name. shaar_list_profiles lists them.")
  private static let tabID = id("The id of the tab.")
  private static let windowID = id("The id of the window.")
  private static let ref = id("The ref of the element in the last snapshot, such as @e14.")
  private static let snapshotGeneration = id("The snapshotGeneration of that snapshot, as text.")
  private static let timeout = AgentMCPArgument(
    .number(1...Int64(AgentMethod.longestWaitMilliseconds)),
    "Give up after this many milliseconds.")
  private static let saveAs = AgentMCPArgument(
    .line(maxBytes: 4_096), "Also copy the file to this full path, where no file is yet.")

  private static func id(_ description: String) -> AgentMCPArgument {
    .init(.line(maxBytes: AgentParameterLimits.maxSelectorUTF8Bytes), description)
  }

  private static func url(_ description: String) -> AgentMCPArgument {
    .init(.line(maxBytes: AgentURLPolicy.maxURLLength), description)
  }
}
