// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol

/// Errors raised while reading fill values from standard input.
public enum CLIStdinError: Error, Equatable, Sendable {
  case tooLarge(maxBytes: Int)
  case invalidUTF8
  case containsNULByte
  case timeout
  case readFailed(errno: Int32)

  public var agentErrorCode: AgentErrorCode {
    switch self {
    case .timeout:
      return .timeout
    case .tooLarge, .invalidUTF8, .containsNULByte, .readFailed:
      return .invalidArgument
    }
  }

  public var exitCode: AgentExitCode {
    agentErrorCode.exitCode
  }

  public var message: String {
    switch self {
    case .tooLarge(let maxBytes):
      return "Standard input exceeded maximum allowed size (\(maxBytes) bytes)."
    case .invalidUTF8:
      return "Standard input is not valid UTF-8."
    case .containsNULByte:
      return "Standard input must not contain NUL bytes."
    case .timeout:
      return "Timed out waiting for standard input."
    case .readFailed(let code):
      return "Failed to read standard input (errno \(code))."
    }
  }
}

/// Internal error when `screenshot --out` cannot materialize a valid image from the RPC response.
private enum CLIScreenshotMaterializationError: Error {
  case missingOrInvalidBase64
}

/// Internal error when `download --wait --save-as` receives malformed inline base64 data.
private enum CLIDownloadMaterializationError: Error {
  case invalidBase64
}

/// Testable orchestrator for `shaar` CLI execution, stdin handling, safe file output, and JSON output.
public struct ShaarCLIRunner: Sendable {
  public static let maxStdinBytes: Int = CLIArgumentParser.maxFillValueUTF8Bytes
  /// Extra client-side transport margin added on top of server wait/open/download timeouts so
  /// structured server timeout responses arrive before the client closes the socket.
  public static let serverWaitTransportMargin: Duration = .seconds(2)

  private static let screenshotBase64Keys: [String] = [
    "imageBase64",
    "dataBase64",
    "inlineBase64",
    "pngBase64",
  ]

  private static let downloadBase64Keys: [String] = [
    "dataBase64",
    "contentBase64",
  ]

  public typealias ClientFactory = @Sendable (SocketEndpointConfiguration) -> any ShaarRPCClient
  public typealias StdinReader = @Sendable () throws -> String
  public typealias TimedStdinReader = @Sendable (ContinuousClock.Instant) throws -> String
  /// Throws if not everything could be written, so that the exit code never promises an output that
  /// is not there.
  public typealias StdoutWriter = @Sendable (Data) throws -> Void
  public typealias StderrWriter = @Sendable (String) -> Void
  public typealias PathCanonicalizer = @Sendable (String) throws -> String
  public typealias FileWriter = @Sendable (Data, String) throws -> Void
  public typealias FilePathValidator = @Sendable (String) throws -> Void

  /// Maps an `AgentErrorCode` to a CLI process exit code while ensuring `profileDisabled`
  /// collapses identically to `profileNotFound` (exit 4) for anti-enumeration parity.
  public static func exitCode(for errorCode: AgentErrorCode) -> AgentExitCode {
    if errorCode == .profileDisabled {
      return .notFound
    }
    return errorCode.exitCode
  }

  private let environment: [String: String]
  let clientFactory: ClientFactory
  private let timedStdinReader: TimedStdinReader
  let stdoutWriter: StdoutWriter
  let stderrWriter: StderrWriter
  let pathCanonicalizer: PathCanonicalizer
  private let fileWriter: FileWriter
  let downloadFileWriter: FileWriter
  private let filePathValidator: FilePathValidator?
  private let mcpInput: Int32

  public init(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    clientFactory: @escaping ClientFactory = { endpoint in
      ShaarSocketClient(endpoint: endpoint)
    },
    stdinReader: StdinReader? = nil,
    stdoutWriter: @escaping StdoutWriter = ShaarCLIRunner.defaultStdoutWriter,
    stderrWriter: @escaping StderrWriter = ShaarCLIRunner.defaultStderrWriter,
    pathCanonicalizer: @escaping PathCanonicalizer = {
      try CLIPathCanonicalizer.canonicalizeUploadPath($0)
    },
    fileWriter: @escaping FileWriter = { data, path in
      try SafeFileWriter.writeNewFile(data, to: path, applyQuarantine: false)
    },
    downloadFileWriter: @escaping FileWriter = { data, path in
      try SafeFileWriter.writeNewFile(data, to: path, applyQuarantine: true)
    },
    filePathValidator: FilePathValidator? = nil,
    mcpInput: Int32 = STDIN_FILENO
  ) {
    self.environment = environment
    self.clientFactory = clientFactory
    if let stdinReader {
      self.timedStdinReader = { _ in try stdinReader() }
    } else {
      self.timedStdinReader = { deadline in
        try ShaarCLIRunner.defaultStdinReader(deadline: deadline)
      }
    }
    self.stdoutWriter = stdoutWriter
    self.stderrWriter = stderrWriter
    self.pathCanonicalizer = pathCanonicalizer
    self.fileWriter = fileWriter
    self.downloadFileWriter = downloadFileWriter
    self.filePathValidator = filePathValidator
    self.mcpInput = mcpInput
  }

  /// Parses arguments, executes the requested command, writes JSON to stdout, and returns an exit code.
  public func run(arguments: [String]) async -> AgentExitCode {
    let result = await result(of: arguments)
    do {
      try stdoutWriter(result.output)
      return result.exitCode
    } catch {
      return .internalError
    }
  }

  private struct RunResult {
    let output: Data
    let exitCode: AgentExitCode
  }

  private func result(of arguments: [String]) async -> RunResult {
    let fallbackPretty = hasPrettyFlagBeforeSentinel(arguments)
    let parser = CLIArgumentParser(
      environment: environment,
      pathCanonicalizer: pathCanonicalizer)

    let invocation: CLIParsedInvocation
    do {
      invocation = try parser.parse(arguments)
    } catch let error as CLIArgumentError {
      return failure(
        AgentRPCError(code: error.code, message: error.message, hint: error.hint),
        pretty: fallbackPretty)
    } catch {
      return failure(
        AgentRPCError(code: .internalError, message: "Unexpected argument parsing failure."),
        pretty: fallbackPretty)
    }

    let pretty = invocation.global.pretty

    switch invocation.command {
    case .help(let command):
      return RunResult(
        output: Data((CLIArgumentParser.usageText(for: command) + "\n").utf8), exitCode: .ok)

    case .version:
      let payload: JSONValue = .object([
        "tool": .string("shaar"),
        "protocolVersion": .int(Int64(AgentProtocolConstants.protocolVersion)),
        "schemaVersion": .int(Int64(AgentProtocolConstants.schemaVersion)),
      ])
      do {
        let encoded = try CLIOutputFormatter.formatSuccess(data: payload, pretty: pretty)
        return RunResult(output: Self.line(encoded), exitCode: .ok)
      } catch {
        return failure(
          AgentRPCError(code: .internalError, message: "Failed to encode version response."),
          pretty: pretty)
      }

    case .mcp(let readOnly):
      let exitCode = await serveMCP(
        options: invocation.global, readOnly: readOnly, input: mcpInput)
      return RunResult(output: Data(), exitCode: exitCode)

    default:
      break
    }

    var stdinValue: String?
    if case .fill(_, _, _, .stdin) = invocation.command {
      let stdinDeadline = ContinuousClock.now.advanced(
        by: invocation.global.timeout ?? ShaarSocketClient.defaultTimeout)
      do {
        let value = try timedStdinReader(stdinDeadline)
        if value.utf8.contains(0) {
          throw CLIStdinError.containsNULByte
        }
        if value.utf8.count > Self.maxStdinBytes {
          throw CLIStdinError.tooLarge(maxBytes: Self.maxStdinBytes)
        }
        stdinValue = value
      } catch let error as CLIStdinError {
        return failure(
          AgentRPCError(code: error.agentErrorCode, message: error.message),
          pretty: pretty)
      } catch {
        return failure(
          AgentRPCError(code: .internalError, message: "Failed to read value from stdin."),
          pretty: pretty)
      }
    }

    var effectiveInvocation = invocation
    var canonicalOutputPath: String?
    if let localOutputPath = targetOutputPath(for: invocation.command) {
      do {
        let resolved: String
        if let customValidator = filePathValidator {
          try customValidator(localOutputPath)
          resolved = Self.makeAbsoluteStandardizedPath(localOutputPath)
        } else {
          resolved = try SafeFileWriter.canonicalizeNewOutputPath(localOutputPath)
        }
        canonicalOutputPath = resolved
        effectiveInvocation = replacingTargetOutputPath(in: invocation, with: resolved)
      } catch let error as SafeFileWriteError {
        return failure(
          AgentRPCError(code: error.agentErrorCode, message: error.message),
          pretty: pretty)
      } catch {
        return failure(
          AgentRPCError(
            code: .fileAccessRefused, message: "Unable to validate output file path."),
          pretty: pretty)
      }
    }

    let request: AgentRPCRequest
    do {
      request = try CLIArgumentParser.buildRPCRequest(
        from: effectiveInvocation,
        id: .int(1),
        stdinValue: stdinValue)
    } catch let error as CLIArgumentError {
      return failure(
        AgentRPCError(code: error.code, message: error.message, hint: error.hint),
        pretty: pretty)
    } catch {
      return failure(
        AgentRPCError(code: .internalError, message: "Failed to build RPC request."),
        pretty: pretty)
    }

    let endpoint = SocketEndpointConfiguration(
      explicitSocketPath: effectiveInvocation.global.socketPath,
      channel: effectiveInvocation.global.channel)
    let timeout = Self.effectiveTransportTimeout(for: effectiveInvocation)

    if effectiveInvocation.global.verbose {
      stderrWriter(
        "shaar: method=\(request.method.rawValue) channel=\(endpoint.channel.rawValue)\n")
    }

    let client = clientFactory(endpoint)
    let response: AgentRPCResponse
    do {
      response = try await client.send(request, timeout: timeout)
    } catch let error as ShaarSocketClientError {
      if effectiveInvocation.global.verbose {
        let shown = AgentRPCError(code: error.agentErrorCode, message: error.userMessage)
          .sanitizedForWire().message
        stderrWriter("shaar: transport error: \(shown)\n")
      }
      return failure(
        AgentRPCError(
          code: error.agentErrorCode,
          message: error.userMessage,
          hint: error.hint),
        pretty: pretty)
    } catch {
      return failure(
        AgentRPCError(
          code: .internalError,
          message: "Unexpected transport error communicating with Shaar."),
        pretty: pretty)
    }

    let finalResponse: AgentRPCResponse
    do {
      let afterScreenshot = try materializeScreenshotOutputIfNeeded(
        response: response,
        command: effectiveInvocation.command,
        resolvedOutputPath: canonicalOutputPath)
      finalResponse = try materializeDownloadOutputIfNeeded(
        response: afterScreenshot,
        command: effectiveInvocation.command,
        resolvedOutputPath: canonicalOutputPath)
    } catch let error as SafeFileWriteError {
      return failure(
        AgentRPCError(code: error.agentErrorCode, message: error.message),
        pretty: pretty)
    } catch CLIScreenshotMaterializationError.missingOrInvalidBase64 {
      return failure(
        AgentRPCError(
          code: .internalError,
          message: "Screenshot response did not contain valid base64 image data for --out."),
        pretty: pretty)
    } catch CLIDownloadMaterializationError.invalidBase64 {
      return failure(
        AgentRPCError(
          code: .internalError,
          message: "Download response contained malformed inline base64 data for --save-as."),
        pretty: pretty)
    } catch {
      return failure(
        AgentRPCError(
          code: .internalError, message: "Failed to write output file."),
        pretty: pretty)
    }

    let outputResponse = Self.normalizeResponseForOutput(finalResponse)

    do {
      let jsonBytes = try CLIOutputFormatter.formatResponse(outputResponse, pretty: pretty)
      return RunResult(output: Self.line(jsonBytes), exitCode: Self.exitCode(of: outputResponse))
    } catch {
      return failure(
        AgentRPCError(code: .internalError, message: "Failed to encode JSON response."),
        pretty: pretty)
    }
  }

  private static func exitCode(of response: AgentRPCResponse) -> AgentExitCode {
    guard !response.ok else { return .ok }
    return response.error.map { exitCode(for: $0.code) } ?? .internalError
  }

  // MARK: - Default I/O Helpers

  /// Reads UTF-8 bytes from `STDIN_FILENO` bounded by `deadline`, rejecting >1 MiB, NUL, and bad UTF-8.
  public static func defaultStdinReader(deadline: ContinuousClock.Instant) throws -> String {
    try readStdin(from: STDIN_FILENO, deadline: deadline, maxBytes: maxStdinBytes)
  }

  /// Testable bounded `poll()`-backed reader from any readable file descriptor.
  public static func readStdin(
    from fd: Int32,
    deadline: ContinuousClock.Instant,
    maxBytes: Int = maxStdinBytes
  ) throws -> String {
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)

    while true {
      let remaining = ContinuousClock.now.duration(to: deadline)
      if remaining <= .zero {
        throw CLIStdinError.timeout
      }
      let remainingMs = Int32(min(Int64(Int32.max), CLIDurationParser.milliseconds(of: remaining)))

      var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let pollResult = Darwin.poll(&pollFD, 1, remainingMs)
      if pollResult < 0 {
        let err = errno
        if err == EINTR {
          if ContinuousClock.now >= deadline {
            throw CLIStdinError.timeout
          }
          continue
        }
        throw CLIStdinError.readFailed(errno: err)
      }
      if pollResult == 0 {
        throw CLIStdinError.timeout
      }
      if (pollFD.revents & Int16(POLLNVAL)) != 0 {
        throw CLIStdinError.readFailed(errno: EBADF)
      }

      let bytesRead = chunk.withUnsafeMutableBytes { rawBuffer -> Int in
        guard let baseAddress = rawBuffer.baseAddress else { return -1 }
        return Darwin.read(fd, baseAddress, rawBuffer.count)
      }
      if bytesRead > 0 {
        if data.count + bytesRead > maxBytes {
          throw CLIStdinError.tooLarge(maxBytes: maxBytes)
        }
        let slice = chunk.prefix(bytesRead)
        if slice.contains(0) {
          throw CLIStdinError.containsNULByte
        }
        data.append(contentsOf: slice)
        continue
      }
      if bytesRead == 0 {
        break
      }
      let err = errno
      if err == EINTR || err == EAGAIN || err == EWOULDBLOCK {
        if ContinuousClock.now >= deadline {
          throw CLIStdinError.timeout
        }
        continue
      }
      throw CLIStdinError.readFailed(errno: err)
    }

    guard let value = String(data: data, encoding: .utf8) else {
      throw CLIStdinError.invalidUTF8
    }
    return value
  }

  /// Writes bytes directly to `STDOUT_FILENO`, retrying on `EINTR` and partial writes.
  public static func defaultStdoutWriter(_ data: Data) throws {
    try writeAll(data, to: STDOUT_FILENO)
  }

  /// Writes diagnostic text exclusively to `STDERR_FILENO` (never stdout).
  public static func defaultStderrWriter(_ message: String) {
    try? writeAll(Data(message.utf8), to: STDERR_FILENO)
  }

  internal static func writeAll(_ data: Data, to fd: Int32) throws {
    try data.withUnsafeBytes { rawBuffer in
      guard let baseAddress = rawBuffer.baseAddress else { return }
      var offset = 0
      while offset < rawBuffer.count {
        let written = Darwin.write(fd, baseAddress.advanced(by: offset), rawBuffer.count - offset)
        if written > 0 {
          offset += written
        } else if written < 0 && errno == EAGAIN {
          var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
          _ = Darwin.poll(&waiting, 1, -1)
        } else if written == 0 || errno != EINTR {
          throw SafeFileWriteError.ioFailure(errno: errno)
        }
      }
    }
  }

  // MARK: - Internal Helpers

  private static func line(_ json: Data) -> Data {
    json + Data([0x0A])
  }

  private func failure(_ error: AgentRPCError, pretty: Bool) -> RunResult {
    let fallback =
      #"{"ok":false,"schemaVersion":\#(AgentProtocolConstants.schemaVersion),"error":{"code":"internalError","message":"Failed to format error response.","retryable":false}}"#
    let json = try? CLIOutputFormatter.formatError(error, pretty: pretty)
    return RunResult(
      output: Self.line(json ?? Data(fallback.utf8)), exitCode: Self.exitCode(for: error.code))
  }

  /// Normalizes error responses before serializing stdout JSON: collapses `.profileDisabled` and
  /// `.profileNotFound` identically to `AgentProfileSelectionError.profileUnavailableWireError`
  /// and runs `sanitizedForWire()` on all other errors.
  internal static func normalizeResponseForOutput(_ response: AgentRPCResponse) -> AgentRPCResponse
  {
    guard !response.ok, let error = response.error else {
      return response
    }
    let normalizedError = CLIOutputFormatter.normalizeErrorForOutput(error)
    return AgentRPCResponse(
      schemaVersion: response.schemaVersion,
      id: response.id,
      ok: false,
      data: nil,
      untrusted: nil,
      error: normalizedError)
  }

  private func hasPrettyFlagBeforeSentinel(_ arguments: [String]) -> Bool {
    for arg in arguments {
      if arg == "--" { return false }
      if arg == "--pretty" { return true }
    }
    return false
  }

  internal static func effectiveTransportTimeout(for invocation: CLIParsedInvocation) -> Duration {
    let defaultBase: Duration =
      if invocation.command.requiresProfile && !invocation.global.noPrompt {
        ShaarSocketClient.defaultInteractiveApprovalTimeout
      } else {
        ShaarSocketClient.defaultTimeout
      }

    switch invocation.command {
    case .wait(_, _, let waitTimeout):
      let base = waitTimeout ?? invocation.global.timeout ?? defaultBase
      return base + serverWaitTransportMargin
    case .open, .click, .download(.wait):
      let base = invocation.global.timeout ?? defaultBase
      return base + serverWaitTransportMargin
    default:
      return invocation.global.timeout ?? defaultBase
    }
  }

  private func targetOutputPath(for command: CLICommand) -> String? {
    switch command {
    case .screenshot(_, let outPath, _):
      return outPath
    case .download(.get(_, let saveAs)), .download(.wait(let saveAs)):
      return saveAs
    default:
      return nil
    }
  }

  private func replacingTargetOutputPath(
    in invocation: CLIParsedInvocation,
    with canonicalPath: String
  ) -> CLIParsedInvocation {
    switch invocation.command {
    case .screenshot(let tabId, .some, let fullPage):
      return CLIParsedInvocation(
        global: invocation.global,
        command: .screenshot(tabId: tabId, outPath: canonicalPath, fullPage: fullPage))
    case .download(.get(let downloadId, .some)):
      return CLIParsedInvocation(
        global: invocation.global,
        command: .download(.get(downloadId: downloadId, saveAs: canonicalPath)))
    case .download(.wait(.some)):
      return CLIParsedInvocation(
        global: invocation.global, command: .download(.wait(saveAs: canonicalPath)))
    default:
      return invocation
    }
  }

  private static func makeAbsoluteStandardizedPath(_ path: String) -> String {
    if path.hasPrefix("/") {
      return (path as NSString).standardizingPath
    }
    let cwd = FileManager.default.currentDirectoryPath
    return ((cwd as NSString).appendingPathComponent(path) as NSString).standardizingPath
  }

  private func materializeScreenshotOutputIfNeeded(
    response: AgentRPCResponse,
    command: CLICommand,
    resolvedOutputPath: String?
  ) throws -> AgentRPCResponse {
    guard response.ok,
      case .screenshot(_, let rawOutPath?, _) = command
    else {
      return response
    }

    let outPath = resolvedOutputPath ?? rawOutPath
    var untrustedValue = response.untrusted
    var dataDict: [String: JSONValue]
    if case .object(let existing) = response.data {
      dataDict = existing
    } else {
      dataDict = [:]
    }

    // Inspect both `response.untrusted` and `response.data` for the screenshot base64 payload,
    // failing closed on invalid values in either envelope (no fallthrough) and stripping all
    // matching keys across both envelopes.
    var decodedImage: Data?

    if case .object(let untrustedDict) = untrustedValue {
      switch extractScreenshotBase64(from: untrustedDict) {
      case .valid(let imageData):
        decodedImage = imageData
      case .invalid:
        throw CLIScreenshotMaterializationError.missingOrInvalidBase64
      case .absent:
        break
      }
    }

    switch extractScreenshotBase64(from: dataDict) {
    case .valid(let imageData):
      if decodedImage == nil {
        decodedImage = imageData
      }
    case .invalid:
      throw CLIScreenshotMaterializationError.missingOrInvalidBase64
    case .absent:
      break
    }

    guard let imageBytes = decodedImage else {
      // Fail closed: never exit 0 without creating `--out`.
      throw CLIScreenshotMaterializationError.missingOrInvalidBase64
    }

    if case .object(var untrustedDict) = untrustedValue {
      for key in Self.screenshotBase64Keys {
        untrustedDict.removeValue(forKey: key)
      }
      untrustedValue = untrustedDict.isEmpty ? nil : .object(untrustedDict)
    }
    for key in Self.screenshotBase64Keys {
      dataDict.removeValue(forKey: key)
    }

    try fileWriter(imageBytes, outPath)
    dataDict["outputFile"] = .string(outPath)

    return AgentRPCResponse(
      schemaVersion: response.schemaVersion,
      id: response.id,
      ok: true,
      data: .object(dataDict),
      untrusted: untrustedValue,
      error: nil)
  }

  private enum ExtractedScreenshotBase64 {
    case absent
    case valid(Data)
    case invalid
  }

  private func extractScreenshotBase64(
    from dict: [String: JSONValue]
  ) -> ExtractedScreenshotBase64 {
    var matchedData: Data?
    for key in Self.screenshotBase64Keys {
      guard let rawValue = dict[key] else { continue }
      guard case .string(let encoded) = rawValue,
        !encoded.isEmpty,
        let decoded = Data(base64Encoded: encoded),
        !decoded.isEmpty
      else {
        return .invalid
      }
      if matchedData == nil {
        matchedData = decoded
      }
    }
    if let matchedData {
      return .valid(matchedData)
    }
    return .absent
  }

  private enum ExtractedDownloadBase64 {
    case absent
    case valid(Data)
    case invalid
  }

  private static func extractDownloadBase64(
    from dict: [String: JSONValue]
  ) -> ExtractedDownloadBase64 {
    var matchedData: Data?
    for key in downloadBase64Keys {
      guard let rawValue = dict[key] else { continue }
      guard case .string(let encoded) = rawValue,
        let decoded = Data(base64Encoded: encoded)
      else {
        return .invalid
      }
      if matchedData == nil {
        matchedData = decoded
      }
    }
    if let matchedData {
      return .valid(matchedData)
    }
    return .absent
  }

  /// Materializes inline download bytes (`dataBase64` / `contentBase64`) from either
  /// `response.untrusted` or `response.data` into `saveAs` with `downloadFileWriter`.
  /// Fails closed with `CLIDownloadMaterializationError.invalidBase64` on malformed or non-string
  /// base64 values in either envelope.
  static func materializeDownloadOutput(
    response: AgentRPCResponse,
    saveAs: String,
    downloadFileWriter: FileWriter
  ) throws -> AgentRPCResponse {
    guard response.ok else {
      return response
    }

    var untrustedValue = response.untrusted
    var dataDict: [String: JSONValue]
    if case .object(let existing) = response.data {
      dataDict = existing
    } else {
      dataDict = [:]
    }

    var decodedPayload: Data?
    var untrustedHadPayload = false
    var dataHadPayload = false

    if case .object(let untrustedDict) = untrustedValue {
      switch extractDownloadBase64(from: untrustedDict) {
      case .valid(let data):
        decodedPayload = data
        untrustedHadPayload = true
      case .invalid:
        throw CLIDownloadMaterializationError.invalidBase64
      case .absent:
        break
      }
    }

    switch extractDownloadBase64(from: dataDict) {
    case .valid(let data):
      if decodedPayload == nil {
        decodedPayload = data
      }
      dataHadPayload = true
    case .invalid:
      throw CLIDownloadMaterializationError.invalidBase64
    case .absent:
      break
    }

    guard let bytes = decodedPayload else {
      return response
    }

    try downloadFileWriter(bytes, saveAs)

    if untrustedHadPayload, case .object(var untrustedDict) = untrustedValue {
      for key in downloadBase64Keys {
        untrustedDict.removeValue(forKey: key)
      }
      untrustedValue = untrustedDict.isEmpty ? nil : .object(untrustedDict)
    }
    if dataHadPayload {
      for key in downloadBase64Keys {
        dataDict.removeValue(forKey: key)
      }
    }
    dataDict["outputFile"] = .string(saveAs)

    return AgentRPCResponse(
      schemaVersion: response.schemaVersion,
      id: response.id,
      ok: true,
      data: .object(dataDict),
      untrusted: untrustedValue,
      error: nil)
  }

  private func materializeDownloadOutputIfNeeded(
    response: AgentRPCResponse,
    command: CLICommand,
    resolvedOutputPath: String?
  ) throws -> AgentRPCResponse {
    guard response.ok,
      let rawSaveAs = targetOutputPath(for: command), case .download = command
    else {
      return response
    }

    let saveAs = resolvedOutputPath ?? rawSaveAs
    return try Self.materializeDownloadOutput(
      response: response,
      saveAs: saveAs,
      downloadFileWriter: downloadFileWriter)
  }
}

@main
struct ShaarCLIEntry {
  static func main() async {
    // Ignore SIGPIPE so closed stdout pipes or host restarts produce clean errors instead of signals.
    _ = Darwin.signal(SIGPIPE, SIG_IGN)
    let exitCode = await ShaarCLIRunner().run(arguments: Array(CommandLine.arguments.dropFirst()))
    Darwin.exit(exitCode.rawValue)
  }
}
