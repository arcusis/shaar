// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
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
    if !output.text.isEmpty {
      let writer = CLIWriter(.standardOutput)
      writer.send(Data((output.text + "\n").utf8))
      await writer.drain()
    }
    if !output.problem.isEmpty {
      let writer = CLIWriter(.standardError)
      writer.send(Data((output.problem + "\n").utf8))
      await writer.drain()
    }
    exit(output.exitCode)
  }

  /// One message per line on standard input, one answer per line on standard output, until the AI
  /// program closes the input. Then nobody waits for an answer any more.
  private static func serve(_ connection: ShaarConnection, version: String) async {
    let session = ShaarSession(connection)
    let (lines, input) = AsyncStream<Data>.makeStream()
    let writer = CLIWriter(.standardOutput) { input.finish() }
    let server = AgentMCPServer(
      version: version, instructions: AgentGuide.short, guide: AgentGuide.text,
      send: writer.send, execute: session.answer)
    Thread.detachNewThread {
      while let line = readLine() {
        if case .terminated = input.yield(Data(line.utf8)) { return }
      }
      input.finish()
    }
    for await line in lines where !line.isEmpty { await server.receive(line) }
    await server.cancelCalls()
    await session.close()
    await server.waitForCalls()
    await writer.drain()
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

/// Only the serial writer touches failed or writes the file. A full stdout pipe must leave the
/// MCP actor free to take cancellations. Drain before exit so the last line is complete.
final class CLIWriter: @unchecked Sendable {
  private let queue = DispatchQueue(label: "com.arcusis.shaar.stdout")
  private let file: FileHandle
  private let onFailure: @Sendable () -> Void
  private var failed = false

  init(_ file: FileHandle, onFailure: @escaping @Sendable () -> Void = {}) {
    self.file = file
    self.onFailure = onFailure
  }

  func send(_ data: Data) {
    queue.async { [self] in
      guard !failed else { return }
      data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
          let count = Darwin.write(
            file.fileDescriptor, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
          if count < 0, errno == EINTR { continue }
          guard count > 0 else {
            // SIGPIPE is ignored in main. EPIPE and other terminal errors end the session once.
            failed = true
            onFailure()
            return
          }
          offset += count
        }
      }
    }
  }

  func drain() async {
    await withCheckedContinuation { continuation in
      queue.async { continuation.resume() }
    }
  }
}
