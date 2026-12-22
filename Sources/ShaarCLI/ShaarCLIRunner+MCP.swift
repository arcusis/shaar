// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Synchronization

/// `shaar mcp`: one message per line on standard input, one answer per line on standard output.
extension ShaarCLIRunner {
  /// Serves until the AI program closes standard input. Then nobody waits for an answer any more, so
  /// calls that still run are stopped.
  func serveMCP(options: CLIGlobalOptions, readOnly: Bool, input: Int32) async -> AgentExitCode {
    if options.verbose { stderrWriter("shaar: serving MCP\n") }
    let client = clientFactory(
      SocketEndpointConfiguration(
        explicitSocketPath: options.socketPath, channel: options.channel))
    let outputIsBroken = Atomic(false)
    let configuration = AgentMCPConfiguration(
      serverVersion: Self.appVersion, pinnedProfile: options.profileSelector, readOnly: readOnly)
    let server = AgentMCPServer(
      configuration: configuration,
      send: { [stdoutWriter] line in
        do { try stdoutWriter(line) } catch { outputIsBroken.store(true, ordering: .relaxed) }
      },
      execute: { request in await answer(request, from: client) })

    var lines = CLILineReader(
      fd: input, maxLineBytes: AgentMCPConfiguration.defaultMaxLineBytes)
    while !outputIsBroken.load(ordering: .relaxed), let line = await lines.next() {
      switch line {
      case .complete(let message): await server.receive(message)
      case .tooLong: await server.refuseTooLongLine()
      }
    }
    await server.cancelCalls()
    await server.waitForCalls()
    return outputIsBroken.load(ordering: .relaxed) ? .internalError : .ok
  }

  /// The tool is part of the app, so it has the version of the app.
  private static var appVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
  }

  private func answer(
    _ request: AgentRPCRequest, from client: any ShaarRPCClient
  ) async -> AgentRPCResponse {
    do {
      let request = try withCheckedPaths(request)
      let response = try await client.send(request, timeout: Self.transportTimeout(for: request))
      guard let saveAs = request.params["saveAs"]?.stringValue else { return response }
      return try Self.materializeDownloadOutput(
        response: response, saveAs: saveAs, downloadFileWriter: downloadFileWriter)
    } catch {
      return AgentRPCResponse(id: request.id, ok: false, error: Self.rpcError(for: error))
    }
  }

  /// The folder in which the AI program started this tool means nothing to an agent, so paths have
  /// to be complete.
  private func withCheckedPaths(_ request: AgentRPCRequest) throws -> AgentRPCRequest {
    var params = request.params
    if let paths = params["paths"]?.arrayValue {
      params["paths"] = .array(
        try paths.compactMap(\.stringValue).map {
          .string(try pathCanonicalizer(try Self.fullPath($0)))
        })
    }
    if let saveAs = params["saveAs"]?.stringValue {
      params["saveAs"] = .string(
        try SafeFileWriter.canonicalizeNewOutputPath(try Self.fullPath(saveAs)))
    }
    return AgentRPCRequest(
      id: request.id, method: request.method, profileSelector: request.profileSelector,
      params: params, clientHint: request.clientHint)
  }

  private static func fullPath(_ path: String) throws -> String {
    guard path.hasPrefix("/") else {
      throw CLIArgumentError(
        code: .invalidArgument, message: "A path must be complete and start with '/'.")
    }
    return path
  }

  /// Long enough for the user to answer a question, and for what Shaar itself waits for.
  private static func transportTimeout(for request: AgentRPCRequest) -> Duration {
    guard request.method.requiresProfile else { return ShaarSocketClient.defaultTimeout }
    let wait = request.params["timeoutMs"]?.intValue.map { Duration.milliseconds($0) } ?? .zero
    return ShaarSocketClient.defaultInteractiveApprovalTimeout + wait + serverWaitTransportMargin
  }

  private static func rpcError(for error: any Error) -> AgentRPCError {
    switch error {
    case let error as CLIArgumentError:
      AgentRPCError(code: error.code, message: error.message, hint: error.hint)
    case let error as SafeFileWriteError:
      AgentRPCError(code: error.agentErrorCode, message: error.message)
    case let error as ShaarSocketClientError:
      AgentRPCError(code: error.agentErrorCode, message: error.userMessage, hint: error.hint)
    default:
      AgentRPCError(code: .internalError, message: "The answer of Shaar could not be used.")
    }
  }
}
