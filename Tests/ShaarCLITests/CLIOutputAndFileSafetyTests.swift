// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol
import Synchronization
import Testing

@testable import ShaarCLI

private struct FixedClient: ShaarRPCClient {
  let answer: AgentRPCResponse

  func send(_ request: AgentRPCRequest, timeout: Duration) async throws -> AgentRPCResponse {
    answer
  }
}

private final class Output: Sendable {
  private let data = Mutex(Data())

  func add(_ more: Data) { data.withLock { $0.append(more) } }
  var text: String { data.withLock { String(decoding: $0, as: UTF8.self) } }
}

@Suite("Shaar CLI output and files")
struct CLIOutputAndFileSafetyTests {
  private static func newFolder() throws -> String {
    let folder = "/private/tmp/shaar-cli-f-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
    return folder
  }

  private static func run(
    _ arguments: [String], answer: AgentRPCResponse = .success(id: .int(1))
  ) async -> (code: AgentExitCode, output: String, diagnostics: String) {
    let output = Output()
    let diagnostics = Output()
    let runner = ShaarCLIRunner(
      environment: [:], clientFactory: { _ in FixedClient(answer: answer) },
      stdoutWriter: { output.add($0) }, stderrWriter: { diagnostics.add(Data($0.utf8)) })
    let code = await runner.run(arguments: arguments)
    return (code, output.text, diagnostics.text)
  }

  // MARK: - What is printed

  @Test(arguments: [
    "\u{7F}", "\u{9B}2J", "\u{85}", "\u{61C}", "\u{200F}", "\u{2028}", "\u{202E}gpj.exe",
    "\u{2066}",
  ])
  func charactersATerminalObeysAreOnlyShown(part: String) async throws {
    let title = "Sample \(part) \u{5D0} \u{1F600}"
    let answer = AgentRPCResponse(
      id: .int(1), ok: true, data: .object([:]), untrusted: .object(["title": .string(title)]))
    let result = await Self.run(["tabs", "--profile", "Sample"], answer: answer)

    let scalar = try #require(part.unicodeScalars.first)
    #expect(!result.output.unicodeScalars.contains(scalar))
    #expect(result.output.contains("\u{5D0} \u{1F600}"))
    let read = try JSONDecoder().decode(JSONValue.self, from: Data(result.output.utf8))
    #expect(read["untrusted"]?["title"] == .string(title))
  }

  @Test func theSocketPathCannotWriteToTheTerminal() async {
    let diagnostics = Output()
    let runner = ShaarCLIRunner(
      environment: ["SHAAR_SOCKET": "/private/tmp/no\u{1B}]0;title\u{7}\u{9B}31m/s"],
      stdoutWriter: { _ in }, stderrWriter: { diagnostics.add(Data($0.utf8)) })
    let code = await runner.run(arguments: ["--verbose", "status"])
    #expect(code == .unavailable || code == .usageError)
    #expect(diagnostics.text.contains("transport error"))
    for control in ["\u{1B}", "\u{7}", "\u{9B}"] {
      #expect(!diagnostics.text.contains(control))
    }
  }

  @Test(arguments: [
    ["fill", "@e1", "-Winter2026secret"],
    ["fill", "@e1", "--Winter2026secret=1"],
    ["fill", "@e1", "one", "Winter2026secret"],
    ["fill", "@e1", "x", "--tab", "-Winter2026secret"],
    ["open", "x", "https://user:Winter2026secret@example.test/reset"],
    ["open", "x", "https://example.test/reset?token=Winter2026secret"],
    ["open", "x", "https://example.test/reset#Winter2026secret"],
    ["https://user:Winter2026secret@example.test/reset"],
  ])
  func errorsDoNotRepeatSecrets(arguments: [String]) async {
    let result = await Self.run(arguments + ["--profile", "Sample"])
    #expect(result.code == .usageError)
    #expect(!result.output.contains("Winter2026secret"))
  }

  @Test func errorsStillSayWhichArgumentIsWrong() async {
    let flag = await Self.run(["open", "https://example.test", "--colour"])
    #expect(flag.output.contains("--colour"))
    let address = await Self.run(["open", "x", "https://user@example.test/a/b?c=d"])
    #expect(address.output.contains("'https://example.test/a/b'"))
  }

  @Test func aMissingAndASwitchedOffProfileGiveTheSameAnswer() async {
    func result(of code: AgentErrorCode) async -> (code: AgentExitCode, output: String) {
      let answer = AgentRPCResponse.failure(
        id: .int(1), code: code, message: "Text for \(code.rawValue).")
      let result = await Self.run(["tabs", "--profile", "Sample"], answer: answer)
      return (result.code, result.output)
    }
    let missing = await result(of: .profileNotFound)
    let switchedOff = await result(of: .profileDisabled)
    #expect(missing == switchedOff)
    #expect(!missing.output.contains("Text for"))
  }

  @Test func anOutputThatCannotBeWrittenIsAnError() async throws {
    let runner = ShaarCLIRunner(
      environment: [:], stdoutWriter: { _ in throw SafeFileWriteError.ioFailure(errno: EBADF) },
      stderrWriter: { _ in })
    #expect(await runner.run(arguments: ["--version"]) == .internalError)
    #expect(await runner.run(arguments: ["--help"]) == .internalError)
    #expect(throws: SafeFileWriteError.ioFailure(errno: EBADF)) {
      try ShaarCLIRunner.writeAll(Data("text".utf8), to: -1)
    }
  }

  @Test func aSlowReaderGetsTheWholeOutput() async throws {
    var ends: [Int32] = [0, 0]
    try #require(Darwin.pipe(&ends) == 0)
    let (readEnd, writeEnd) = (ends[0], ends[1])
    _ = Darwin.fcntl(writeEnd, F_SETFL, O_NONBLOCK)
    let sent = Data(repeating: 0x61, count: 1_000_000)
    let received = Output()
    let done = DispatchSemaphore(value: 0)
    Thread {
      usleep(100_000)
      let reader = FileHandle(fileDescriptor: readEnd, closeOnDealloc: true)
      received.add((try? reader.readToEnd()) ?? Data())
      done.signal()
    }.start()
    try await onOwnThread { try ShaarCLIRunner.writeAll(sent, to: writeEnd) }
    Darwin.close(writeEnd)
    #expect(try await done.arrives())
    #expect(received.text.utf8.count == sent.count)
  }

  @Test func helpExplainsExitCodesAndPlaces() async {
    let help = await Self.run(["help"])
    #expect(help.code == .ok)
    for code in AgentExitCode.allCases {
      #expect(help.output.contains("\n  \(code.rawValue)  "), "exit code \(code.rawValue)")
    }
    let upload = await Self.run(["help", "upload"])
    #expect(upload.output == CLIArgumentParser.usageText(for: "upload") + "\n")
    #expect(upload.output.contains("hidden files"))
    let fill = await Self.run(["fill", "--help"])
    #expect(fill.output.contains("other programs"))
  }

  // MARK: - Files

  /// Runs with the writer the tool really uses.
  @Test func aSavedDownloadIsMarkedAsComingFromTheInternet() async throws {
    let folder = try Self.newFolder()
    defer { try? FileManager.default.removeItem(atPath: folder) }
    let path = "\(folder)/report.txt"
    let content = Data("invented report".utf8)
    let answer = AgentRPCResponse.success(
      id: .int(1), data: .object(["dataBase64": .string(content.base64EncodedString())]))
    let result = await Self.run(
      ["download", "--wait", "--save-as", path, "--profile", "Sample"],
      answer: answer)

    #expect(result.code == .ok)
    #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == content)
    #expect(Darwin.getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
  }

  @Test func aSecondNameOfAHiddenFileIsRefused() throws {
    let folder = try Self.newFolder()
    defer { try? FileManager.default.removeItem(atPath: folder) }
    let (hidden, open) = ("\(folder)/.key", "\(folder)/holiday.txt")
    try Data("invented key".utf8).write(to: URL(fileURLWithPath: hidden))
    try #require(Darwin.link(hidden, open) == 0)
    let error = #expect(throws: CLIArgumentError.self) {
      try CLIPathCanonicalizer.canonicalizeUploadPath(open)
    }
    #expect(error?.code == .fileAccessRefused)
    try FileManager.default.removeItem(atPath: hidden)
    #expect(try CLIPathCanonicalizer.canonicalizeUploadPath(open) == open)
  }

  /// Another program swaps a folder for a link to a hidden one, again and again, while the tool reads
  /// and writes in a folder below it.
  @Test func aFolderThatIsSwappedAllTheTimeNeverOpensTheHiddenOne() async throws {
    let base = try Self.newFolder()
    defer { try? FileManager.default.removeItem(atPath: base) }
    let files = FileManager.default
    for folder in ["shared", ".secret"] {
      try files.createDirectory(atPath: "\(base)/\(folder)/sub", withIntermediateDirectories: true)
      try Data("text".utf8).write(to: URL(fileURLWithPath: "\(base)/\(folder)/sub/a.txt"))
    }
    try files.createSymbolicLink(
      atPath: "\(base)/other", withDestinationPath: "\(base)/.secret")
    let swapper = Repeater {
      _ = Darwin.renamex_np("\(base)/shared", "\(base)/other", UInt32(RENAME_SWAP))
    }
    var accepted = 0
    var hiddenPaths = 0
    let end = ContinuousClock.now.advanced(by: .seconds(3))
    var round = 0
    while ContinuousClock.now < end {
      round += 1
      if let path = try? CLIPathCanonicalizer.canonicalizeUploadPath("\(base)/shared/sub/a.txt") {
        accepted += 1
        hiddenPaths += path.contains(".secret") ? 1 : 0
      }
      try? SafeFileWriter.writeNewFile(Data("x".utf8), to: "\(base)/shared/sub/new-\(round).txt")
    }
    try await swapper.stop()

    #expect(accepted > 0)
    #expect(hiddenPaths == 0)
    #expect(try files.contentsOfDirectory(atPath: "\(base)/.secret/sub") == ["a.txt"])
  }

  /// Another program creates the same file at the same moment. Its file is never written to.
  @Test func aFileThatAppearsMeanwhileIsNeverOverwritten() async throws {
    let folder = try Self.newFolder()
    defer { try? FileManager.default.removeItem(atPath: folder) }
    let path = "\(folder)/a.txt"
    let other = Repeater {
      let file = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
      guard file >= 0 else { return }
      _ = Darwin.write(file, "theirs", 6)
      Darwin.close(file)
    }
    let ours = Data("ours".utf8)
    var saved = 0
    var mixed = 0
    let end = ContinuousClock.now.advanced(by: .seconds(3))
    while ContinuousClock.now < end {
      if (try? SafeFileWriter.writeNewFile(ours, to: path)) != nil {
        saved += 1
        mixed += (try? Data(contentsOf: URL(fileURLWithPath: path))) == ours ? 0 : 1
      }
      Darwin.unlink(path)
    }
    try await other.stop()
    #expect(saved > 0)
    #expect(mixed == 0)
  }

  @Test func specialFilesAndEndlessNamesAreRefusedAtOnce() throws {
    let folder = try Self.newFolder()
    defer { try? FileManager.default.removeItem(atPath: folder) }
    try #require(Darwin.mkfifo("\(folder)/pipe.txt", 0o600) == 0)
    let paths = [
      "\(folder)/pipe.txt", "\(folder)/pipe.txt/..namedfork/rsrc", "/dev/fd/0", "/.vol/1/2",
      "\(folder)/\(String(repeating: "n", count: 300))",
      folder + String(repeating: "/dddddddddd", count: 200),
    ]
    for path in paths {
      #expect(throws: CLIArgumentError.self) {
        try CLIPathCanonicalizer.canonicalizeUploadPath(path)
      }
      #expect(throws: SafeFileWriteError.self) {
        try SafeFileWriter.writeNewFile(Data("x".utf8), to: path)
      }
    }
  }
}

/// Does something again and again on its own thread until it is stopped.
private final class Repeater: Sendable {
  private let isStopped = Mutex(false)
  private let ended = DispatchSemaphore(value: 0)

  init(_ step: @escaping @Sendable () -> Void) {
    Thread { [self] in
      while !isStopped.withLock({ $0 }) { step() }
      ended.signal()
    }.start()
  }

  func stop() async throws {
    isStopped.withLock { $0 = true }
    #expect(try await ended.arrives())
  }
}
