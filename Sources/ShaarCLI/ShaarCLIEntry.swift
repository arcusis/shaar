// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import ShaarAgentProtocol

/// Errors raised while reading sensitive fill values from standard input.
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
  public static let maxStdinBytes: Int = 1_048_576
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
  public typealias StdoutWriter = @Sendable (Data) -> Void
  public typealias StderrWriter = @Sendable (String) -> Void
  public typealias PathCanonicalizer = @Sendable (String) throws -> String
  public typealias FileWriter = @Sendable (Data, String) throws -> Void
  public typealias FilePathValidator = @Sendable (String) throws -> Void
  public typealias MCPRunner =
    @Sendable (
      CLIMCPOptions,
      @escaping @Sendable () -> any ShaarRPCClient,
      @escaping StderrWriter
    ) async -> AgentExitCode

  /// Default `shaar mcp` adapter connecting `AgentMCPCommand` to `ShaarRPCClient`.
  public static func defaultMCPRunner(
    options: CLIMCPOptions,
    clientFactory: @escaping @Sendable () -> any ShaarRPCClient,
    stderrWriter: @escaping StderrWriter
  ) async -> AgentExitCode {
    await runDefaultMCP(
      options: options,
      clientFactory: clientFactory,
      stderrWriter: stderrWriter,
      inputFD: STDIN_FILENO,
      outputFD: STDOUT_FILENO,
      errorFD: STDERR_FILENO,
      installSignalHandlers: true)
  }

  /// Testable `shaar mcp` adapter with injectable POSIX file descriptors and signal-handler flag.
  public static func runDefaultMCP(
    options: CLIMCPOptions,
    clientFactory: @escaping @Sendable () -> any ShaarRPCClient,
    stderrWriter: @escaping StderrWriter,
    inputFD: Int32,
    outputFD: Int32,
    errorFD: Int32,
    installSignalHandlers: Bool,
    pathCanonicalizer: @escaping PathCanonicalizer = CLIPathCanonicalizer.canonicalizeUploadPath,
    downloadFileWriter: @escaping FileWriter = { data, path in
      try SafeFileWriter.writeNewFile(data, to: path, applyQuarantine: true)
    }
  ) async -> AgentExitCode {
    _ = stderrWriter
    let exitCode = await AgentMCPCommand.run(
      options: options,
      inputFD: inputFD,
      outputFD: outputFD,
      errorFD: errorFD,
      installSignalHandlers: installSignalHandlers
    ) { request in
      await executeMCPRequest(
        request,
        clientFactory: clientFactory,
        pathCanonicalizer: pathCanonicalizer,
        downloadFileWriter: downloadFileWriter)
    }
    return AgentExitCode(rawValue: exitCode) ?? .internalError
  }

  /// Validates and canonicalizes upload/download file paths, executes an MCP RPC request, and
  /// materializes inline download bytes from either `untrusted` or `data` (failing closed on
  /// malformed or non-string payloads).
  internal static func executeMCPRequest(
    _ request: AgentRPCRequest,
    clientFactory: @escaping @Sendable () -> any ShaarRPCClient,
    pathCanonicalizer: @escaping PathCanonicalizer = CLIPathCanonicalizer.canonicalizeUploadPath,
    downloadFileWriter: @escaping FileWriter = { data, path in
      try SafeFileWriter.writeNewFile(data, to: path, applyQuarantine: true)
    }
  ) async -> AgentRPCResponse {
    var effectiveRequest = request
    var canonicalSaveAs: String?

    if request.method == .upload {
      guard case .array(let rawPaths) = request.params["paths"] else {
        return .failure(
          id: request.id,
          code: .invalidArgument,
          message: "Parameter 'paths' must be an array of file paths.")
      }
      guard !rawPaths.isEmpty else {
        return .failure(
          id: request.id,
          code: .invalidArgument,
          message: "Parameter 'paths' must not be empty.")
      }
      var canonicalPaths: [JSONValue] = []
      canonicalPaths.reserveCapacity(rawPaths.count)
      for item in rawPaths {
        guard case .string(let rawPath) = item else {
          return .failure(
            id: request.id,
            code: .invalidArgument,
            message: "Parameter 'paths' must contain only string file paths.")
        }
        do {
          canonicalPaths.append(.string(try pathCanonicalizer(rawPath)))
        } catch let error as CLIArgumentError {
          return .failure(
            id: request.id,
            code: error.code,
            message: error.message,
            hint: error.hint)
        } catch {
          return .failure(
            id: request.id,
            code: .fileAccessRefused,
            message: "Unable to validate upload file path.")
        }
      }
      var updatedParams = request.params
      updatedParams["paths"] = .array(canonicalPaths)
      effectiveRequest = AgentRPCRequest(
        schemaVersion: request.schemaVersion,
        id: request.id,
        method: request.method,
        profileSelector: request.profileSelector,
        params: updatedParams,
        clientHint: request.clientHint)
    } else if request.method == .downloadWait,
      let rawSaveAsValue = request.params["saveAs"],
      !rawSaveAsValue.isNull
    {
      guard case .string(let rawSaveAs) = rawSaveAsValue else {
        return .failure(
          id: request.id,
          code: .invalidArgument,
          message: "Parameter 'saveAs' must be a string file path.")
      }
      do {
        let resolved = try SafeFileWriter.canonicalizeNewOutputPath(rawSaveAs)
        canonicalSaveAs = resolved
        var updatedParams = request.params
        updatedParams["saveAs"] = .string(resolved)
        effectiveRequest = AgentRPCRequest(
          schemaVersion: request.schemaVersion,
          id: request.id,
          method: request.method,
          profileSelector: request.profileSelector,
          params: updatedParams,
          clientHint: request.clientHint)
      } catch let error as SafeFileWriteError {
        return .failure(
          id: request.id,
          code: error.agentErrorCode,
          message: error.message)
      } catch {
        return .failure(
          id: request.id,
          code: .fileAccessRefused,
          message: "Unable to validate download output file path.")
      }
    }

    let timeout: Duration
    if let timeoutMs = effectiveRequest.params["timeoutMs"]?.intValue, timeoutMs > 0 {
      timeout = .milliseconds(min(timeoutMs, 300_000)) + Self.serverWaitTransportMargin
    } else {
      timeout = ShaarSocketClient.defaultTimeout
    }
    let response: AgentRPCResponse
    do {
      response = try await clientFactory().send(effectiveRequest, timeout: timeout)
    } catch let error as ShaarSocketClientError {
      return .failure(
        id: request.id,
        code: error.agentErrorCode,
        message: error.userMessage,
        hint: error.hint)
    } catch {
      return .failure(
        id: request.id,
        code: .internalError,
        message: "Unexpected transport error communicating with Shaar.")
    }

    if let saveAs = canonicalSaveAs, response.ok {
      do {
        return try Self.materializeDownloadOutput(
          response: response,
          saveAs: saveAs,
          downloadFileWriter: downloadFileWriter)
      } catch let error as SafeFileWriteError {
        return .failure(
          id: request.id,
          code: error.agentErrorCode,
          message: error.message)
      } catch CLIDownloadMaterializationError.invalidBase64 {
        return .failure(
          id: request.id,
          code: .internalError,
          message: "Download response contained malformed inline base64 data.")
      } catch {
        return .failure(
          id: request.id,
          code: .internalError,
          message: "Failed to write download output file.")
      }
    }
    return response
  }

  /// Maps an `AgentErrorCode` to a CLI process exit code while ensuring `profileDisabled`
  /// collapses identically to `profileNotFound` (exit 4) for anti-enumeration parity.
  public static func exitCode(for errorCode: AgentErrorCode) -> AgentExitCode {
    if errorCode == .profileDisabled {
      return .notFound
    }
    return errorCode.exitCode
  }

  private let environment: [String: String]
  private let clientFactory: ClientFactory
  private let timedStdinReader: TimedStdinReader
  private let stdoutWriter: StdoutWriter
  private let stderrWriter: StderrWriter
  private let pathCanonicalizer: PathCanonicalizer
  private let fileWriter: FileWriter
  private let downloadFileWriter: FileWriter
  private let filePathValidator: FilePathValidator?
  private let mcpRunner: MCPRunner

  public init(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    clientFactory: @escaping ClientFactory = { endpoint in
      ShaarSocketClient(endpoint: endpoint)
    },
    stdinReader: StdinReader? = nil,
    stdoutWriter: @escaping StdoutWriter = ShaarCLIRunner.defaultStdoutWriter,
    stderrWriter: @escaping StderrWriter = ShaarCLIRunner.defaultStderrWriter,
    pathCanonicalizer: @escaping PathCanonicalizer = CLIPathCanonicalizer.canonicalizeUploadPath,
    fileWriter: @escaping FileWriter = { data, path in
      try SafeFileWriter.writeNewFile(data, to: path, applyQuarantine: false)
    },
    downloadFileWriter: @escaping FileWriter = { data, path in
      try SafeFileWriter.writeNewFile(data, to: path, applyQuarantine: true)
    },
    filePathValidator: FilePathValidator? = nil,
    mcpRunner: @escaping MCPRunner = ShaarCLIRunner.defaultMCPRunner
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
    self.mcpRunner = mcpRunner
  }

  /// Parses arguments, executes the requested command, writes JSON to stdout, and returns an exit code.
  public func run(arguments: [String]) async -> AgentExitCode {
    let fallbackPretty = hasPrettyFlagBeforeSentinel(arguments)
    let parser = CLIArgumentParser(
      environment: environment,
      pathCanonicalizer: pathCanonicalizer)

    let invocation: CLIParsedInvocation
    do {
      invocation = try parser.parse(arguments)
    } catch let error as CLIArgumentError {
      emitError(
        AgentRPCError(code: error.code, message: error.message, hint: error.hint),
        pretty: fallbackPretty)
      return Self.exitCode(for: error.code)
    } catch {
      emitError(
        AgentRPCError(code: .internalError, message: "Unexpected argument parsing failure."),
        pretty: fallbackPretty)
      return .internalError
    }

    let pretty = invocation.global.pretty

    switch invocation.command {
    case .help:
      stdoutWriter(Data((CLIArgumentParser.usageText + "\n").utf8))
      return .ok

    case .version:
      let payload: JSONValue = .object([
        "tool": .string("shaar"),
        "protocolVersion": .int(Int64(AgentProtocolConstants.protocolVersion)),
        "schemaVersion": .int(Int64(AgentProtocolConstants.schemaVersion)),
      ])
      do {
        let encoded = try CLIOutputFormatter.formatSuccess(data: payload, pretty: pretty)
        writeJSONLine(encoded)
        return .ok
      } catch {
        emitError(
          AgentRPCError(code: .internalError, message: "Failed to encode version response."),
          pretty: pretty)
        return .internalError
      }

    case .mcp(let mcpOptions):
      let endpoint = SocketEndpointConfiguration(
        explicitSocketPath: mcpOptions.socketPath,
        channel: mcpOptions.channel)
      let factory = clientFactory
      return await mcpRunner(mcpOptions, { factory(endpoint) }, stderrWriter)

    default:
      break
    }

    var stdinValue: String?
    if case .fill(_, _, _, .stdin, _) = invocation.command {
      let stdinDeadline = ContinuousClock.now.advanced(
        by: invocation.global.timeout ?? ShaarSocketClient.defaultTimeout)
      do {
        let value = try timedStdinReader(stdinDeadline)
        if value.utf8.contains(0) {
          throw CLIStdinError.containsNULByte
        }
        stdinValue = value
      } catch let error as CLIStdinError {
        emitError(
          AgentRPCError(code: error.agentErrorCode, message: error.message),
          pretty: pretty)
        return error.exitCode
      } catch {
        emitError(
          AgentRPCError(code: .internalError, message: "Failed to read value from stdin."),
          pretty: pretty)
        return .internalError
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
        emitError(
          AgentRPCError(code: error.agentErrorCode, message: error.message),
          pretty: pretty)
        return Self.exitCode(for: error.agentErrorCode)
      } catch {
        emitError(
          AgentRPCError(
            code: .fileAccessRefused, message: "Unable to validate output file path."),
          pretty: pretty)
        return .policyRefused
      }
    }

    let request: AgentRPCRequest
    do {
      request = try CLIArgumentParser.buildRPCRequest(
        from: effectiveInvocation,
        id: .int(1),
        stdinValue: stdinValue)
    } catch let error as CLIArgumentError {
      emitError(
        AgentRPCError(code: error.code, message: error.message, hint: error.hint),
        pretty: pretty)
      return Self.exitCode(for: error.code)
    } catch {
      emitError(
        AgentRPCError(code: .internalError, message: "Failed to build RPC request."),
        pretty: pretty)
      return .internalError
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
        stderrWriter("shaar: transport error: \(error.userMessage)\n")
      }
      emitError(
        AgentRPCError(
          code: error.agentErrorCode,
          message: error.userMessage,
          hint: error.hint),
        pretty: pretty)
      return Self.exitCode(for: error.agentErrorCode)
    } catch {
      emitError(
        AgentRPCError(
          code: .internalError,
          message: "Unexpected transport error communicating with Shaar."),
        pretty: pretty)
      return .internalError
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
      emitError(
        AgentRPCError(code: error.agentErrorCode, message: error.message),
        pretty: pretty)
      return Self.exitCode(for: error.agentErrorCode)
    } catch CLIScreenshotMaterializationError.missingOrInvalidBase64 {
      emitError(
        AgentRPCError(
          code: .internalError,
          message: "Screenshot response did not contain valid base64 image data for --out."),
        pretty: pretty)
      return .internalError
    } catch CLIDownloadMaterializationError.invalidBase64 {
      emitError(
        AgentRPCError(
          code: .internalError,
          message: "Download response contained malformed inline base64 data for --save-as."),
        pretty: pretty)
      return .internalError
    } catch {
      emitError(
        AgentRPCError(
          code: .internalError, message: "Failed to write output file."),
        pretty: pretty)
      return .internalError
    }

    do {
      let jsonBytes = try CLIOutputFormatter.formatResponse(finalResponse, pretty: pretty)
      writeJSONLine(jsonBytes)
    } catch {
      emitError(
        AgentRPCError(code: .internalError, message: "Failed to encode JSON response."),
        pretty: pretty)
      return .internalError
    }

    if finalResponse.ok {
      return .ok
    }
    guard let errorCode = finalResponse.error?.code else {
      return .internalError
    }
    return Self.exitCode(for: errorCode)
  }

  // MARK: - Default I/O Helpers

  /// Reads UTF-8 bytes from `STDIN_FILENO` with a strict size limit, NUL check, and poll timeout.
  public static func defaultStdinReader() throws -> String {
    let deadline = ContinuousClock.now.advanced(by: ShaarSocketClient.defaultTimeout)
    return try defaultStdinReader(deadline: deadline)
  }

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
  public static func defaultStdoutWriter(_ data: Data) {
    writeAllBestEffort(data, to: STDOUT_FILENO)
  }

  /// Writes diagnostic text exclusively to `STDERR_FILENO` (never stdout).
  public static func defaultStderrWriter(_ message: String) {
    writeAllBestEffort(Data(message.utf8), to: STDERR_FILENO)
  }

  private static func writeAllBestEffort(_ data: Data, to fd: Int32) {
    data.withUnsafeBytes { rawBuffer in
      guard let baseAddress = rawBuffer.baseAddress else { return }
      var offset = 0
      while offset < rawBuffer.count {
        let written = Darwin.write(fd, baseAddress.advanced(by: offset), rawBuffer.count - offset)
        if written > 0 {
          offset += written
        } else if written < 0 && errno == EINTR {
          continue
        } else {
          return
        }
      }
    }
  }

  // MARK: - Internal Helpers

  private func writeJSONLine(_ jsonBytes: Data) {
    var output = Data(capacity: jsonBytes.count + 1)
    output.append(jsonBytes)
    output.append(0x0A)
    stdoutWriter(output)
  }

  private func emitError(_ error: AgentRPCError, pretty: Bool) {
    if let encoded = try? CLIOutputFormatter.formatError(error, pretty: pretty) {
      writeJSONLine(encoded)
      return
    }
    let fallback =
      #"{"ok":false,"schemaVersion":\#(AgentProtocolConstants.schemaVersion),"error":{"code":"internalError","message":"Failed to format error response.","retryable":false}}"#
    writeJSONLine(Data(fallback.utf8))
  }

  private func hasPrettyFlagBeforeSentinel(_ arguments: [String]) -> Bool {
    for arg in arguments {
      if arg == "--" { return false }
      if arg == "--pretty" { return true }
    }
    return false
  }

  internal static func effectiveTransportTimeout(for invocation: CLIParsedInvocation) -> Duration {
    switch invocation.command {
    case .wait(_, _, _, _, _, _, let waitTimeout):
      let base = waitTimeout ?? invocation.global.timeout ?? ShaarSocketClient.defaultTimeout
      return base + serverWaitTransportMargin
    case .open, .download(.wait):
      let base = invocation.global.timeout ?? ShaarSocketClient.defaultTimeout
      return base + serverWaitTransportMargin
    default:
      return invocation.global.timeout ?? ShaarSocketClient.defaultTimeout
    }
  }

  private func targetOutputPath(for command: CLICommand) -> String? {
    switch command {
    case .screenshot(_, let outPath, _, _, _, _, _, _):
      return outPath
    case .download(.wait(_, let saveAs)):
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
    case .screenshot(
      let tabId, .some, let fullPage, let ref, let snapshotGen, let format, let quality,
      let inline):
      return CLIParsedInvocation(
        global: invocation.global,
        command: .screenshot(
          tabId: tabId,
          outPath: canonicalPath,
          fullPage: fullPage,
          ref: ref,
          snapshotGen: snapshotGen,
          format: format,
          quality: quality,
          inline: inline))
    case .download(.wait(let tabId, .some)):
      return CLIParsedInvocation(
        global: invocation.global,
        command: .download(.wait(tabId: tabId, saveAs: canonicalPath)))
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
      case .screenshot(_, let rawOutPath?, _, _, _, _, _, let inline) = command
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
    // stripping from whichever envelope carried it when `--inline` is not requested.
    var decodedImage: Data?

    if case .object(var untrustedDict) = untrustedValue,
      let (key, imageData) = extractScreenshotBase64(from: untrustedDict)
    {
      decodedImage = imageData
      if !inline {
        untrustedDict.removeValue(forKey: key)
        untrustedValue = untrustedDict.isEmpty ? nil : .object(untrustedDict)
      }
    } else if let (key, imageData) = extractScreenshotBase64(from: dataDict) {
      decodedImage = imageData
      if !inline {
        dataDict.removeValue(forKey: key)
      }
    }

    guard let imageBytes = decodedImage else {
      // Fail closed: never exit 0 without creating `--out`.
      throw CLIScreenshotMaterializationError.missingOrInvalidBase64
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

  private func extractScreenshotBase64(
    from dict: [String: JSONValue]
  ) -> (key: String, data: Data)? {
    for key in Self.screenshotBase64Keys {
      guard case .string(let encoded) = dict[key] else { continue }
      guard !encoded.isEmpty, let decoded = Data(base64Encoded: encoded), !decoded.isEmpty else {
        return nil
      }
      return (key, decoded)
    }
    return nil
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
  private static func materializeDownloadOutput(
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
      case .download(.wait(_, let rawSaveAs?)) = command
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
