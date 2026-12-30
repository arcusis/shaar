// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Answers a program that speaks the Model Context Protocol (MCP): groups related commands
/// into tools and passes the calls on.
public actor AgentMCPServer {
  public typealias Send = @Sendable (Data) -> Void
  public typealias Execute = @Sendable (AgentRequest) async -> AgentResponse

  public struct HandoffState: Codable, Equatable, Sendable {
    public var agent: String?
    public var protocolVersion: String?
    public var initialized: Bool

    public init(agent: String? = nil, protocolVersion: String? = nil, initialized: Bool = false) {
      self.agent = agent
      self.protocolVersion = protocolVersion
      self.initialized = initialized
    }
  }

  /// Newest first. A program that asks for another version is offered the newest.
  private static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

  private let version: String
  private let instructions: String
  /// Too long for the instructions: some programs repeat those with every tool.
  private let guide: String
  private let send: Send
  private let execute: Execute
  /// What the program calls itself.
  private var agent: String?
  private var protocolVersion: String?
  private var initialized = false
  private var calls: [AgentMCPMessage.ID: Task<Void, Never>] = [:]
  /// The newest call for each tab.
  private var latest: [String: AgentMCPMessage.ID] = [:]
  private var idleWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
  private var onIdle: (@Sendable () -> Void)?

  public init(
    version: String, instructions: String, guide: String, send: @escaping Send,
    execute: @escaping Execute, handoff: HandoffState? = nil
  ) {
    self.version = version
    self.instructions = instructions
    self.guide = guide
    self.send = send
    self.execute = execute
    if let handoff {
      self.agent = handoff.agent
      self.protocolVersion = handoff.protocolVersion
      self.initialized = handoff.initialized
    }
  }

  /// Takes one message. A call goes on after this returns, so that several run at once and the next
  /// message can cancel it.
  public func receive(_ line: Data) {
    guard let message = AgentMCPMessage(line: line) else {
      return refuse(nil, .invalidRequest, "This is not a message of JSON-RPC 2.0.")
    }
    guard let id = message.id else { return note(message) }
    switch message.method {
    case "initialize": greet(message.params, id)
    case "ping": answer(id, [:])
    case "tools/list": answer(id, ["tools": .array(Self.tools)])
    case "tools/call": call(message.params, id)
    default: refuse(id, .methodNotFound, "There is no method '\(message.method)'.")
    }
  }

  public var hasActiveCalls: Bool {
    !calls.isEmpty
  }

  public func waitForCalls() async {
    while let call = calls.values.first { await call.value }
  }

  /// Waits until all in-flight calls complete, or returns `false` if `timeout` elapses first.
  public func waitForCalls(timeout: Duration) async -> Bool {
    if calls.isEmpty { return true }
    let token = UUID()
    let timeoutTask = Task {
      try? await Task.sleep(for: timeout)
      self.finishIdleWaiter(token, drained: false)
    }
    let drained = await withCheckedContinuation { continuation in
      if calls.isEmpty {
        continuation.resume(returning: true)
      } else {
        idleWaiters[token] = continuation
      }
    }
    timeoutTask.cancel()
    return drained
  }

  public func setOnIdle(_ handler: (@Sendable () -> Void)?) {
    onIdle = handler
  }

  private func finishIdleWaiter(_ token: UUID, drained: Bool) {
    idleWaiters.removeValue(forKey: token)?.resume(returning: drained)
  }

  public func cancelCalls() {
    for call in calls.values { call.cancel() }
  }

  public var handoffState: HandoffState {
    HandoffState(agent: agent, protocolVersion: protocolVersion, initialized: initialized)
  }

  public func notifyToolsListChanged() {
    write(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])
  }

  public func reportInternalError(id: JSONValue? = nil, message: String) {
    write([
      "jsonrpc": "2.0", "id": id ?? .null,
      "error": ["code": -32603, "message": .string(message)],
    ])
  }

  public static func method(in line: Data) -> String? {
    AgentMCPMessage(line: line)?.method
  }

  private func note(_ message: AgentMCPMessage) {
    guard message.method == "notifications/cancelled",
      let id = message.params["requestId"].flatMap(AgentMCPMessage.ID.init)
    else { return }
    calls[id]?.cancel()
  }

  private static let groups = [
    (
      "folder",
      "Create, rename, move or delete folders. parentFolder is an id or name, empty for root."
    ),
    ("space", "Manage spaces. Change can reassign a profile. Delete removes tabs."),
    ("favorite", "Add a tab or move or remove a favorite."),
    (
      "profile",
      "Manage profiles. Open behind or switch in a window. Delete erases data and spaces unless reassigned."
    ),
    (
      "settings",
      "List preferences, get by key or set a typed value. Defaults to the current profile."
    ),
  ]

  private static let tools: [JSONValue] = {
    let singles = AgentCommand.commands.filter { command in
      !groups.contains { command.words.hasPrefix($0.0 + " ") }
    }
    return [guideTool] + singles.map(\.tool)
      + groups.map { group, summary in
        let commands = AgentCommand.cli.filter { $0.words.hasPrefix(group + " ") }
        let actions = commands.map { $0.verb }
        let inputs = commands.compactMap { command -> String? in
          let required = command.options.filter(\.isRequired).map(\.name)
          guard !required.isEmpty else { return nil }
          return command.verb + "(" + required.joined(separator: ",") + ")"
        }
        var properties: [String: JSONValue] = [
          "action": ["enum": .array(actions.map(JSONValue.string)), "type": "string"]
        ]
        for command in commands {
          for option in command.options {
            properties[option.name] = option.schema(for: command.method)
          }
        }
        return [
          "name": .string("shaar_" + group),
          "description": .string(summary + " " + inputs.joined(separator: ", ")),
          "inputSchema": [
            "type": "object", "properties": .object(properties), "required": ["action"],
          ],
        ]
      }
  }()

  private static let guideTool: JSONValue = [
    "name": "shaar_guide", "description": "Read how to work well with these tools.",
    "inputSchema": ["type": "object"], "annotations": ["readOnlyHint": true],
  ]

  private func greet(_ params: [String: JSONValue], _ id: AgentMCPMessage.ID) {
    agent =
      params["clientInfo"]?["title"]?.stringValue ?? params["clientInfo"]?["name"]?.stringValue
    let wanted = params["protocolVersion"]?.stringValue
    let negotiated = Self.protocolVersions.first { $0 == wanted } ?? Self.protocolVersions[0]
    protocolVersion = negotiated
    initialized = true
    answer(
      id,
      [
        "protocolVersion": .string(negotiated),
        "capabilities": ["tools": ["listChanged": true]],
        "serverInfo": ["name": "shaar", "version": .string(version)],
        "instructions": .string(instructions),
      ])
  }

  private func call(_ params: [String: JSONValue], _ id: AgentMCPMessage.ID) {
    if params["name"] == Self.guideTool["name"] {
      return answer(id, Self.result(of: AgentResponse(.string(guide))))
    }
    guard let name = params["name"]?.stringValue else {
      return refuse(id, .invalidParams, "Missing tool name.")
    }
    var arguments = params["arguments"]?.objectValue ?? [:]
    let command: AgentCommand
    if let group = Self.groups.first(where: { "shaar_" + $0.0 == name }) {
      guard let action = arguments.removeValue(forKey: "action")?.stringValue,
        let match = AgentCommand.cli.first(where: { $0.words == group.0 + " " + action })
      else { return refuse(id, .invalidParams, "Unknown action for \(name).") }
      command = match
    } else {
      // Older clients can keep calling the individual tools. Never allow an action to
      // turn the read-only profiles tool into a mutation.
      guard let match = AgentCommand.commands.first(where: { $0.toolName == name }),
        arguments["action"] == nil
      else { return refuse(id, .invalidParams, "There is no such tool or action.") }
      command = match
    }
    if let action = command.action { arguments["action"] = .string(action.rawValue) }
    guard calls[id] == nil else {
      return refuse(id, .invalidRequest, "A call with this id is still running.")
    }
    if arguments["inline"] != nil || arguments["webmcp"] != nil {
      return answer(
        id, Self.result(of: AgentResponse(AgentError(.invalidArgument, "Unknown option."))))
    }
    if command.method == .screenshot || command.method == .drag || command.webMCP != nil,
      let problem = command.problem(in: arguments)
    {
      return answer(id, Self.result(of: AgentResponse(AgentError(.invalidArgument, problem))))
    }
    if let operation = command.webMCP { arguments["webmcp"] = .string(operation) }
    let request = AgentRequest(command.method, arguments, agent: agent)
    let tabs = orderedTabs(for: request)
    let before = tabs.compactMap { latest[$0].flatMap { calls[$0] } }
    for tab in tabs { latest[tab] = id }
    calls[id] = Task {
      for call in before { await call.value }
      let response = Task.isCancelled ? AgentResponse(.null) : await execute(request)
      calls[id] = nil
      // A client can reuse this ID for a later call on a different tab.
      for tab in tabs where latest[tab] == id { latest[tab] = nil }
      // The program expects no answer to a call that it cancelled.
      if !Task.isCancelled {
        answer(id, Self.result(of: response, asJSON: name == "shaar_settings"))
      }
      if calls.isEmpty {
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters.values { waiter.resume(returning: true) }
        onIdle?()
      }
    }
  }

  /// A program may send several calls without waiting. Those for one tab are done in their order,
  /// so that a form is filled in before it is sent. Observers and dialog replies must run alongside
  /// actions. In particular, the next click may be what satisfies a wait.
  private func orderedTabs(for request: AgentRequest) -> [String] {
    switch request.method {
    case .dialog, .wait, .console, .network: []
    default: request.texts("tab")
    }
  }

  /// The model reads the content, so an error of a command is part of it.
  private static func result(of response: AgentResponse, asJSON: Bool = false) -> JSONValue {
    if let error = response.error {
      let text = "\(error.code.rawValue): \(error.message)"
      return ["content": [["type": "text", "text": .string(text)]], "isError": true]
    }
    let result = response.result ?? .null
    if asJSON, let data = try? JSONEncoder().encode(result) {
      return [
        "content": [["type": "text", "text": .string(String(decoding: data, as: UTF8.self))]]
      ]
    }
    if let picture = result["picture"] {
      let mimeType = result["mimeType"] ?? "image/png"
      return ["content": [["type": "image", "data": picture, "mimeType": mimeType]]]
    }
    return ["content": [["type": "text", "text": .string(result.plainText)]]]
  }

  // MARK: - Answers

  private enum Problem: Int64 {
    case invalidRequest = -32600
    case methodNotFound = -32601
    case invalidParams = -32602
  }

  private func answer(_ id: AgentMCPMessage.ID, _ result: JSONValue) {
    write(["jsonrpc": "2.0", "id": id.value, "result": result])
  }

  private func refuse(_ id: AgentMCPMessage.ID?, _ problem: Problem, _ message: String) {
    write([
      "jsonrpc": "2.0", "id": id?.value ?? .null,
      "error": ["code": .int(problem.rawValue), "message": .string(message)],
    ])
  }

  /// JSON writes a line break inside a text as `\n`, so the only real one is at the end.
  private func write(_ answer: JSONValue) {
    guard let line = try? JSONEncoder().encode(answer) else { return }
    send(line + Data("\n".utf8))
  }
}

/// One message from the program that uses the server (JSON-RPC 2.0).
struct AgentMCPMessage {
  enum ID: Hashable {
    case number(Int64)
    case text(String)

    init?(_ value: JSONValue) {
      switch value {
      case .int(let number): self = .number(number)
      case .string(let text): self = .text(text)
      default: return nil
      }
    }

    var value: JSONValue {
      switch self {
      case .number(let number): .int(number)
      case .text(let text): .string(text)
      }
    }
  }

  /// Missing in a notification, which is never answered.
  let id: ID?
  let method: String
  let params: [String: JSONValue]

  init?(line: Data) {
    guard let message = try? JSONDecoder().decode(JSONValue.self, from: line),
      let method = message["method"]?.stringValue
    else { return nil }
    id = message["id"].flatMap(ID.init)
    self.method = method
    params = message["params"]?.objectValue ?? [:]
  }
}

extension AgentCommand {
  /// `tab open` is the tool `shaar_tab_open`.
  var toolName: String { "shaar_" + words.replacing(" ", with: "_") }

  fileprivate var verb: String { String(words.drop(while: { $0 != " " }).dropFirst()) }

  fileprivate var tool: JSONValue {
    let properties = options.map { ($0.name, $0.schema(for: method)) }
    var schema: [String: JSONValue] = [
      "type": "object", "properties": .object(Dictionary(uniqueKeysWithValues: properties)),
    ]
    let required = options.filter(\.isRequired).map { JSONValue.string($0.name) }
    if !required.isEmpty { schema["required"] = .array(required) }
    var tool: [String: JSONValue] = [
      "name": .string(toolName),
      "description": .string(
        oneOf.isEmpty ? summary : "\(summary) Give one of: \(oneOf.joined(separator: ", "))."),
      "inputSchema": .object(schema),
    ]
    // A tool without the hint is one that changes something.
    if onlyReads { tool["annotations"] = ["readOnlyHint": true] }
    return .object(tool)
  }
}

extension AgentCommand.Option {
  fileprivate func schema(for method: AgentMethod) -> JSONValue {
    var schema: [String: JSONValue] = [:]
    // Describe units and non-obvious behavior once. The type and name cover simple fields.
    switch name {
    case "timeout", "after", "focus", "index", "point", "count", "amount", "wait", "fullPage",
      "files", "from":
      schema["description"] = .string(summary)
    case "folder" where !isRequired: schema["description"] = .string(summary)
    case "tab" where kind == .list: schema["description"] = .string(summary)
    default: break
    }
    switch kind {
    case .scalar: schema["type"] = ["string", "integer", "boolean"]
    case .text:
      schema["type"] = "string"
      // Omit repeated ID hints from tools/list. The snapshot tool explains refs.
      if ["tab", "ref", "window"].contains(name) { schema["description"] = nil }
    case .number:
      schema["type"] = "integer"
      if let minimum { schema["minimum"] = .int(minimum) }
    case .flag:
      schema["type"] = "boolean"
      if name == "stopOnError" { schema["default"] = true }
    case .actions:
      schema["type"] = "array"
      schema["minItems"] = 1
      schema["maxItems"] = .int(Int64(AgentCommand.maximumActions))
      schema["items"] = [
        "type": "object", "required": ["action"],
        "properties": [
          "action": [
            "type": "string",
            "enum": .array(AgentCommand.batchMethods.map { .string($0.rawValue) }),
          ]
        ],
      ]
    case .object: schema["type"] = "object"
    case .list:
      schema["type"] = "array"
      schema["items"] = ["type": "string"]
    case .choice(let choices):
      schema["type"] = "string"
      schema["enum"] = .array(choices.map { .string($0) })
    }
    if ["tab", "ref", "window", "profile", "folder", "space", "favorite", "name", "url", "timeout"]
      .contains(name)
    {
      schema["description"] = nil
    }
    if method == .screenshot {
      // Keep tools/list within the client budget. The tool description and constraints
      // cover these options. The CLI still prints their full help.
      schema["description"] = nil
      if name == "format" { schema["default"] = "png" }
      if name == "quality" {
        schema["minimum"] = 1
        schema["maximum"] = 100
      }
    }
    return .object(schema)
  }
}
