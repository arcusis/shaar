// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// How one method is written: as a command of the tool `shaar`, as a tool of the MCP server and as
/// a message to the app. All three, the checks and the help are made from this one description.
public struct AgentCommand: Sendable {
  public struct Option: Sendable {
    public enum Kind: Equatable, Sendable {
      case text, number, flag, list, actions, scalar, object
      case choice([String])
    }

    public let name: String
    public let kind: Kind
    public let summary: String
    public let isRequired: Bool
    public private(set) var minimum: Int64?

    package func problem(with value: JSONValue, as label: String) -> String? {
      if let wanted = kind.mismatch(with: value) {
        return "'\(label)' has to be \(wanted)."
      }
      if let minimum, let number = value.intValue, number < minimum {
        return "'\(label)' has to be at least \(minimum)."
      }
      return nil
    }

    /// `fullPage` is written `--full-page` on the command line.
    public var flag: String {
      "--" + name.map { $0.isUppercase ? "-\($0.lowercased())" : String($0) }.joined()
    }
  }

  /// Workspace operations share the profiles request. Without an action it still lists profiles.
  public enum Action: String, Sendable, CaseIterable {
    case folderMove, spaceRename, spaceSwitch
    case profileCreate, profileRename, profileSwitch, profileOpen, profileDelete
    case settingsList, settingsGet, settingsSet
  }

  public let action: Action?

  /// WebMCP shares the serialized page-text transport. Keep the operation out of the
  /// public schemas so a read-only tool cannot be used to invoke another tool.
  public let webMCP: String?
  public let method: AgentMethod
  /// What is typed after `shaar`, such as `tab open`.
  public let words: String
  public let summary: String
  public let options: [Option]
  /// The option that can also be given without its name.
  public let bareOption: String?
  /// Exactly one of these has to be there.
  public let oneOf: [String]
  /// Whether it changes nothing, neither in Shaar nor on a page.
  public let onlyReads: Bool

  init(
    _ method: AgentMethod, _ words: String, _ summary: String, _ options: [Option] = [],
    bare bareOption: String? = nil, oneOf: [String] = [], onlyReads: Bool = false,
    action: Action? = nil, webMCP: String? = nil
  ) {
    self.action = action
    self.webMCP = webMCP
    self.method = method
    self.words = words
    self.summary = summary
    self.options = options
    self.bareOption = bareOption
    self.oneOf = oneOf
    self.onlyReads = onlyReads
  }

  public static func of(_ method: AgentMethod) -> AgentCommand {
    all.first { $0.method == method }!
  }

  /// What is wrong with these values. `nil` if nothing is.
  public func problem(in params: [String: JSONValue]) -> String? {
    if method == .profiles, action == nil, let value = params["action"] {
      guard let action = value.stringValue.flatMap(Action.init(rawValue:)),
        let command = Self.workspace.first(where: { $0.action == action })
      else { return "Unknown workspace action." }
      var options = params
      options.removeValue(forKey: "action")
      return command.problem(in: options)
    }
    if method == .text, webMCP == nil, let operation = params["webmcp"] {
      guard let command = Self.webTools.first(where: { $0.webMCP == operation.stringValue }) else {
        return "Unknown WebMCP operation."
      }
      return command.problem(in: params.filter { $0.key != "webmcp" })
    }
    if webMCP == "call", params["name"] == "" { return "A tool name is required." }
    // Only the CLI with an explicit --out needs the bytes even for a large picture.
    for name in params.keys.sorted() where !options.contains(where: { $0.name == name }) {
      if method == .screenshot, name == "inline", params[name] == true { continue }
      return "'\(words)' has no option '\(name)'."
    }
    for option in options {
      guard let value = params[option.name] else {
        if option.isRequired { return "'\(words)' needs '\(option.name)'." }
        continue
      }
      if let problem = option.problem(with: value, as: option.name) { return problem }
    }
    if method == .drag, let steps = params["steps"]?.intValue, !(1...100).contains(steps) {
      return "'steps' has to be from 1 to 100."
    }
    if method == .screenshot {
      for key in ["width", "height"] {
        if let size = params[key]?.intValue, !(1...16_384).contains(size) {
          return "'\(key)' has to be from 1 to 16384."
        }
      }
      if params["format"] == "webp", params["marks"] == true || params["grid"] == true {
        return "Use png or jpeg for overlays."
      }
    }
    if method == .screenshot, let quality = params["quality"]?.intValue {
      guard (1...100).contains(quality) else { return "'quality' has to be from 1 to 100." }
      guard params["format"] == "jpeg" || params["format"] == "webp" else {
        return "'quality' needs 'format' set to jpeg or webp."
      }
    }
    if !oneOf.isEmpty, oneOf.count(where: { params[$0] != nil }) != 1 {
      return "'\(words)' needs exactly one of: \(oneOf.joined(separator: ", "))."
    }
    if method == .snapshot, params["ref"] != nil && params["selector"] != nil {
      return "Give either 'ref' or 'selector'."
    }
    if method == .batch {
      do {
        _ = try AgentRequest(.batch, params).batchActions()
      } catch {
        return error.message
      }
    }
    return nil
  }

  static let batchMethods: [AgentMethod] = [
    .click, .fill, .type, .press, .choose, .hover, .scroll, .wait,
  ]
  static let maximumActions = 100
}

extension AgentRequest {
  /// Validate the entire workflow before the first action can change the page.
  public func batchActions() throws(AgentError) -> [AgentRequest] {
    guard let actions = params["actions"]?.arrayValue,
      (1...AgentCommand.maximumActions).contains(actions.count)
    else {
      throw AgentError(.invalidArgument, "Give 1 to \(AgentCommand.maximumActions) actions.")
    }
    var steps: [AgentRequest] = []
    for (index, action) in actions.enumerated() {
      guard var options = action.objectValue,
        let name = options.removeValue(forKey: "action")?.stringValue,
        let method = AgentMethod(rawValue: name), AgentCommand.batchMethods.contains(method)
      else {
        throw AgentError(.invalidArgument, "Step \(index + 1) needs a supported 'action'.")
      }
      guard options["tab"] == nil else {
        throw AgentError(.invalidArgument, "Give 'tab' once for the whole batch.")
      }
      options["tab"] = params["tab"]
      if let problem = AgentCommand.of(method).problem(in: options) {
        throw AgentError(.invalidArgument, "Step \(index + 1): \(problem)")
      }
      steps.append(AgentRequest(method, options, agent: agent))
    }
    return steps
  }
}

extension AgentCommand.Option.Kind {
  fileprivate func mismatch(with value: JSONValue) -> String? {
    switch self {
    case .scalar:
      value.stringValue != nil || value.boolValue != nil || value.intValue != nil
        ? nil : "text, true, false or a whole number"
    case .object: value.objectValue == nil ? "a JSON object" : nil
    case .text: value.stringValue == nil ? "text" : nil
    case .number: value.intValue == nil ? "a whole number" : nil
    case .flag: value.boolValue == nil ? "true or false" : nil
    case .actions: value.arrayValue == nil ? "an array of actions" : nil
    case .list: value.textsValue == nil ? "a list of texts" : nil
    case .choice(let choices):
      value.stringValue.map(choices.contains) == true
        ? nil : "one of: \(choices.joined(separator: ", "))"
    }
  }
}
