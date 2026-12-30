// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol

/// The command line tool `shaar`. Each browser command is one request to the app.
struct ShaarTool: Sendable {
  struct Output: Equatable {
    var text = ""
    var problem = ""
    var exitCode: Int32 = 0
  }

  let answer: @Sendable (AgentRequest) async -> AgentResponse
  let version: String
  let serve: @Sendable () async -> Void
  var serveHandoff: (@Sendable (Int32) async -> Void)?
  var environment = ProcessInfo.processInfo.environment
  var folder = FileManager.default.currentDirectoryPath

  func run(_ arguments: [String]) async -> Output {
    if arguments.last == "--help" || arguments.last == "-h", !arguments.contains("--") {
      return Output(text: ToolHelp.text(for: Array(arguments.dropLast())))
    }
    let rest = Array(arguments.dropFirst())
    switch arguments.first {
    case nil, "help", "--help", "-h": return Output(text: ToolHelp.text(for: rest))
    case "version", "--version", "-v": return Output(text: version)
    case "mcp":
      if rest.count == 2, rest[0] == "--handoff-fd", let fd = Int32(rest[1]), let serveHandoff {
        await serveHandoff(fd)
      } else {
        await serve()
      }
      return Output()
    case "skills": return Output(text: AgentGuide.text)
    case "setup": return AgentSetup.run(rest)
    default: break
    }
    let isJSON = arguments.contains("--json")
    do {
      let result = try await self.result(of: ToolArguments(arguments))
      return Output(text: isJSON ? json(["result": result]) : result.plainText)
    } catch {
      return failure(error, isJSON: isJSON)
    }
  }

  private func result(of arguments: ToolArguments) async throws(AgentError) -> JSONValue {
    var params = arguments.params
    if let files = params["files"]?.arrayValue {
      params["files"] = .array(files.compactMap(\.stringValue).map { .string(fullPath($0)) })
    }
    let agent = arguments.agent ?? AgentSetup.programName(in: environment)
    let response = await answer(AgentRequest(arguments.method, params, agent: agent))
    if let error = response.error { throw error }
    let result = response.result ?? .null
    guard let picture = result["picture"]?.stringValue.flatMap({ Data(base64Encoded: $0) }) else {
      return result
    }
    return ["path": .string(try save(picture, to: arguments.output))]
  }

  private func failure(_ error: AgentError, isJSON: Bool) -> Output {
    let code = error.code.rawValue
    let exitCode = error.code.exitCode
    guard isJSON else { return Output(problem: "\(code): \(error.message)", exitCode: exitCode) }
    let details: JSONValue = ["code": .string(code), "message": .string(error.message)]
    return Output(text: json(["error": details]), exitCode: exitCode)
  }

  private func json(_ value: JSONValue) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
  }

  private func save(_ picture: Data, to path: String?) throws(AgentError) -> String {
    let name = "shaar-\(UUID().uuidString).png"
    let place =
      path.map(fullPath) ?? FileManager.default.temporaryDirectory.appending(path: name).path
    do {
      try picture.write(to: URL(filePath: place))
      return place
    } catch {
      throw AgentError(
        .invalidArgument, "The picture could not be saved. \(error.localizedDescription)")
    }
  }

  private func fullPath(_ path: String) -> String {
    let path = (path as NSString).expandingTildeInPath
    return URL(filePath: path, relativeTo: URL(filePath: folder, directoryHint: .isDirectory))
      .standardizedFileURL.path
  }
}
