// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol

@main
enum ShaarMain {
  static func main() async {
    signal(SIGPIPE, SIG_IGN)
    let connection = Self.connection
    let version = app?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    let tool = ShaarTool(
      answer: connection.answer, version: version,
      serve: { await serve(connection, version: version) })
    let output = await tool.run(Array(CommandLine.arguments.dropFirst()))
    if !output.text.isEmpty { write(Data((output.text + "\n").utf8), to: .standardOutput) }
    if !output.problem.isEmpty { write(Data((output.problem + "\n").utf8), to: .standardError) }
    exit(output.exitCode)
  }

  /// One message per line on standard input, one answer per line on standard output, until the AI
  /// program closes the input. Then nobody waits for an answer any more.
  private static func serve(_ connection: ShaarConnection, version: String) async {
    let session = ShaarSession(connection)
    let server = AgentMCPServer(
      version: version, instructions: AgentGuide.short, guide: AgentGuide.text,
      send: { write($0, to: .standardOutput) }, execute: session.answer)
    let lines = AsyncStream<Data> { continuation in
      Thread.detachNewThread {
        while let line = readLine() { continuation.yield(Data(line.utf8)) }
        continuation.finish()
      }
    }
    for await line in lines where !line.isEmpty { await server.receive(line) }
    await server.cancelCalls()
    await session.close()
    await server.waitForCalls()
  }

  private static func write(_ data: Data, to file: FileHandle) {
    try? file.write(contentsOf: data)
  }

  /// The app this tool is part of. A link to the tool may stand anywhere.
  private static var app: Bundle? {
    guard let tool = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
    return Bundle(url: tool.appending(path: "../../..").standardizedFileURL)
  }

  /// Whoever listens at a place of the user's own is not opened from here.
  private static var connection: ShaarConnection {
    if let place = ProcessInfo.processInfo.environment["SHAAR_SOCKET"] {
      return ShaarConnection(path: place)
    }
    let isPreview = app?.bundleIdentifier?.hasSuffix(".engine-preview") == true
    return ShaarConnection(
      path: AgentSocket.path(isPreview: isPreview), app: app.flatMap(ShaarApp.init))
  }
}
