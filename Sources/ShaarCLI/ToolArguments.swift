// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol

/// What was typed after `shaar`, read with the help of ``AgentCommand``.
struct ToolArguments: Equatable {
  let method: AgentMethod
  var params: [String: JSONValue] = [:]
  /// Print the answer as JSON.
  var isJSON = false
  /// Where to save a picture.
  var output: String?
  var agent: String?

  init(_ arguments: [String]) throws(AgentError) {
    let command = AgentCommand.cli.first {
      arguments.starts(with: $0.words.split(separator: " ").map(String.init))
    }
    guard let command else {
      throw AgentError(.invalidArgument, "There is no such command. 'shaar help' lists them.")
    }
    method = command.method
    var rest = arguments.dropFirst(command.words.split(separator: " ").count)
    var bare: [String] = []
    while let word = rest.popFirst() {
      if word == "--" {
        bare += rest
        break
      }
      guard word.hasPrefix("--") else {
        bare.append(word)
        continue
      }
      let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      try take(String(parts[0]), parts.count > 1 ? String(parts[1]) : nil, &rest, command)
    }
    if command.action == .settingsSet, bare.count == 2, params["value"] == nil {
      params["value"] = Self.scalar(bare.removeLast())
    }
    try take(bare, command)
    if let problem = command.problem(in: params) { throw AgentError(.invalidArgument, problem) }
    if let operation = command.webMCP { params["webmcp"] = .string(operation) }
    if output != nil { params["inline"] = true }
    if method == .screenshot, output == nil, let format = params["format"]?.stringValue,
      format != "png"
    {
      output =
        FileManager.default.temporaryDirectory
        .appending(path: "shaar-\(UUID().uuidString).\(format)").path
    }
    if let action = command.action { params["action"] = .string(action.rawValue) }
  }

  private static func scalar(_ value: String) -> JSONValue {
    if let flag = Bool(value) { return .bool(flag) }
    if let number = Int64(value) { return .int(number) }
    return .string(value)
  }

  private mutating func take(
    _ flag: String, _ value: String?, _ rest: inout ArraySlice<String>, _ command: AgentCommand
  ) throws(AgentError) {
    if flag == "--json" {
      isJSON = true
      return
    }
    let option = command.options.first { $0.flag == flag }
    if let option, option.kind == .flag {
      guard let flagValue = Bool(value ?? "true") else {
        throw AgentError(.invalidArgument, "'\(flag)' takes true or false.")
      }
      params[option.name] = .bool(flagValue)
      return
    }
    let takesPicture = flag == "--out" && command.method == .screenshot
    guard option != nil || takesPicture || flag == "--agent" else {
      throw AgentError(.invalidArgument, "'\(command.words)' has no option '\(flag)'.")
    }
    guard let value = value ?? rest.popFirst() else {
      throw AgentError(.invalidArgument, "'\(flag)' needs a value.")
    }
    if let option { return try set(option, value) }
    if takesPicture { output = value } else { agent = value }
  }

  private mutating func set(
    _ option: AgentCommand.Option, _ value: String
  ) throws(AgentError) {
    switch option.kind {
    case .scalar: params[option.name] = Self.scalar(value)
    case .object:
      guard let object = try? JSONDecoder().decode([String: JSONValue].self, from: Data(value.utf8))
      else {
        throw AgentError(.invalidArgument, "'\(option.flag)' needs a JSON object.")
      }
      params[option.name] = .object(object)
    case .number:
      let number = Int64(value).map(JSONValue.int) ?? .string(value)
      if let problem = option.problem(with: number, as: option.flag) {
        throw AgentError(.invalidArgument, problem)
      }
      params[option.name] = number
    case .actions:
      guard let actions = try? JSONDecoder().decode(JSONValue.self, from: Data(value.utf8)) else {
        throw AgentError(.invalidArgument, "'--actions' needs a JSON array.")
      }
      params[option.name] = actions
    case .list:
      params[option.name] = .array((params[option.name]?.arrayValue ?? []) + [.string(value)])
    case .text, .choice, .flag: params[option.name] = .string(value)
    }
  }

  private mutating func take(_ bare: [String], _ command: AgentCommand) throws(AgentError) {
    if bare.isEmpty { return }
    let option = command.options.first { $0.name == command.bareOption }
    guard let option, bare.count == 1 || option.kind == .list, params[option.name] == nil else {
      throw AgentError(
        .invalidArgument, "'\(bare[bare.count - 1])' is too much. Put a text in quotes.")
    }
    for value in bare { try set(option, value) }
  }
}
