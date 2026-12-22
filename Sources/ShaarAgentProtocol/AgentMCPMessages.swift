// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// One message from the program that uses the server (JSON-RPC 2.0).
struct AgentMCPMessage {
  /// Missing in a notification, which is never answered.
  let id: JSONRPCID?
  let method: String
  /// `nil` if they are not an object.
  let params: [String: JSONValue]?

  init(line: Data) throws(AgentMCPProblem) {
    guard let message = try? AgentIPCFrame.decodeJSON(JSONValue.self, from: line) else {
      throw AgentMCPProblem(
        .parseError, "This is not valid JSON, has a name twice or is nested too deeply.")
    }
    guard case .object(let fields) = message else {
      throw AgentMCPProblem(.invalidRequest, "A message must be one JSON object.")
    }
    switch fields["id"] {
    case nil: id = nil
    case .int(let number): id = .int(number)
    case .string(let text): id = .string(text)
    default: throw AgentMCPProblem(.invalidRequest, "An id must be a whole number or text.")
    }
    guard fields["jsonrpc"]?.stringValue == "2.0", let method = fields["method"]?.stringValue else {
      throw AgentMCPProblem(.invalidRequest, "jsonrpc must be \"2.0\" and method a text.", id: id)
    }
    self.method = method
    params = fields["params"].map(\.objectValue) ?? [:]
  }
}

/// A message that the server cannot work with. Errors of a tool are part of its result instead.
struct AgentMCPProblem: Error {
  enum Code: Int, Encodable {
    case parseError = -32700
    case invalidRequest = -32600
    case methodNotFound = -32601
    case invalidParams = -32602
    case serverBusy = -32000
  }

  let code: Code
  let message: String
  let id: JSONRPCID?

  init(_ code: Code, _ message: String, id: JSONRPCID? = nil) {
    self.code = code
    self.message = AgentUntrustedContent.sanitize(message).sanitized
    self.id = id
  }
}

/// The answers of the server. Each is one line.
enum AgentMCPAnswer {
  private struct Success<Result: Encodable>: Encodable {
    let jsonrpc = "2.0"
    let id: JSONRPCID
    let result: Result
  }

  private struct Failure: Encodable {
    struct Details: Encodable {
      let code: AgentMCPProblem.Code
      let message: String
    }

    let jsonrpc = "2.0"
    /// Written as `null` if the id could not be read.
    let id: JSONValue
    let error: Details
  }

  static func line(id: JSONRPCID, result: some Encodable) throws -> Data {
    try line(Success(id: id, result: result))
  }

  static func line(_ problem: AgentMCPProblem) throws -> Data {
    let id: JSONValue =
      switch problem.id {
      case .int(let number): .int(number)
      case .string(let text): .string(text)
      case nil: .null
      }
    return try line(
      Failure(id: id, error: .init(code: problem.code, message: problem.message)))
  }

  /// JSON writes a line break inside a text as `\n`, so the only real one is at the end.
  private static func line(_ answer: some Encodable) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    return try encoder.encode(answer) + Data("\n".utf8)
  }
}
