// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Dispatch
import Foundation
import ShaarAgentProtocol
import Synchronization

/// Errors raised while parsing `shaar mcp` command-line arguments.
public enum AgentMCPOptionsError: Error, Equatable, Sendable {
  case helpRequested
  case missingValue(flag: String)
  case invalidValue(flag: String, value: String)
  case unknownArgument(String)

  public var message: String {
    switch self {
    case .helpRequested:
      return AgentMCPOptions.usageText
    case .missingValue(let flag):
      return "Missing value for \(flag)."
    case .invalidValue(let flag, _):
      return "Invalid value for \(flag)."
    case .unknownArgument(let argument):
      return "Unknown argument '\(argument)'."
    }
  }
}

/// Parsed CLI options for `shaar mcp`.
public struct AgentMCPOptions: Equatable, Sendable {
  public static let usageText: String = """
    Usage: shaar mcp [options]

    Run Shaar's Model Context Protocol (MCP) JSON-RPC 2.0 server over stdio.

    Options:
      --profile <selector>      Pin all profile-scoped calls to one profile (env: SHAAR_PROFILE)
      --read-only               Disable all mutating tools in this MCP session
      --socket <path>           Override the Shaar agent Unix socket path (env: SHAAR_SOCKET)
      --channel <stable|preview> Select Shaar release channel (env: SHAAR_CHANNEL)
      --verbose                 Write diagnostic logs to stderr
      -h, --help                Show this help text on stderr
    """

  public var profile: String?
  public var readOnly: Bool
  public var socketPath: String?
  public var channel: String?
  public var serverVersion: String
  public var verbose: Bool
  public var maxLineBytes: Int

  public init(
    profile: String? = nil,
    readOnly: Bool = false,
    socketPath: String? = nil,
    channel: String? = nil,
    serverVersion: String = "0.1.0",
    verbose: Bool = false,
    maxLineBytes: Int = AgentMCPConfiguration.defaultMaxLineBytes
  ) {
    self.profile = profile
    self.readOnly = readOnly
    self.socketPath = socketPath
    self.channel = channel
    self.serverVersion = serverVersion
    self.verbose = verbose
    self.maxLineBytes = max(1, maxLineBytes)
  }

  public static func parse(
    _ arguments: [String],
    serverVersion: String = "0.1.0",
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws -> AgentMCPOptions {
    var options = AgentMCPOptions(
      profile: nonEmpty(environment["SHAAR_PROFILE"]),
      readOnly: false,
      socketPath: nonEmpty(environment["SHAAR_SOCKET"]),
      channel: nonEmpty(environment["SHAAR_CHANNEL"]),
      serverVersion: serverVersion,
      verbose: false
    )

    var index = 0
    while index < arguments.count {
      let arg = arguments[index]
      switch arg {
      case "-h", "--help":
        throw AgentMCPOptionsError.helpRequested

      case "--read-only":
        options.readOnly = true

      case "-v", "--verbose":
        options.verbose = true

      case "--profile":
        index += 1
        guard index < arguments.count else {
          throw AgentMCPOptionsError.missingValue(flag: "--profile")
        }
        let value = arguments[index].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
          throw AgentMCPOptionsError.invalidValue(flag: "--profile", value: arguments[index])
        }
        options.profile = value

      case "--socket":
        index += 1
        guard index < arguments.count else {
          throw AgentMCPOptionsError.missingValue(flag: "--socket")
        }
        let value = arguments[index]
        guard !value.isEmpty else {
          throw AgentMCPOptionsError.invalidValue(flag: "--socket", value: value)
        }
        options.socketPath = value

      case "--channel":
        index += 1
        guard index < arguments.count else {
          throw AgentMCPOptionsError.missingValue(flag: "--channel")
        }
        let value = arguments[index]
        guard value == "stable" || value == "preview" else {
          throw AgentMCPOptionsError.invalidValue(flag: "--channel", value: value)
        }
        options.channel = value

      default:
        if let value = splitLongOption(arg, prefix: "--profile=") {
          let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !trimmed.isEmpty else {
            throw AgentMCPOptionsError.invalidValue(flag: "--profile", value: value)
          }
          options.profile = trimmed
        } else if let value = splitLongOption(arg, prefix: "--socket=") {
          guard !value.isEmpty else {
            throw AgentMCPOptionsError.invalidValue(flag: "--socket", value: value)
          }
          options.socketPath = value
        } else if let value = splitLongOption(arg, prefix: "--channel=") {
          guard value == "stable" || value == "preview" else {
            throw AgentMCPOptionsError.invalidValue(flag: "--channel", value: value)
          }
          options.channel = value
        } else {
          throw AgentMCPOptionsError.unknownArgument(arg)
        }
      }
      index += 1
    }

    if let channel = options.channel, channel != "stable" && channel != "preview" {
      throw AgentMCPOptionsError.invalidValue(flag: "--channel", value: channel)
    }

    return options
  }

  private static func nonEmpty(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else {
      return nil
    }
    return trimmed
  }

  private static func splitLongOption(_ argument: String, prefix: String) -> String? {
    guard argument.hasPrefix(prefix) else { return nil }
    return String(argument.dropFirst(prefix.count))
  }
}

/// Thread-safe, unbuffered POSIX file descriptor writer that loops on partial writes and `EINTR`.
public final class POSIXFDWriter: Sendable {
  private let fileDescriptor: Int32
  private let openState = Mutex<Bool>(true)

  public init(fileDescriptor: Int32) {
    self.fileDescriptor = fileDescriptor
  }

  /// Writes all bytes in `data` atomically with respect to concurrent callers.
  @discardableResult
  public func writeAll(_ data: Data) -> Bool {
    guard !data.isEmpty else { return true }
    return openState.withLock { isOpen in
      guard isOpen else { return false }
      let succeeded = data.withUnsafeBytes { rawBuffer -> Bool in
        guard let baseAddress = rawBuffer.baseAddress else { return true }
        var totalWritten = 0
        let count = rawBuffer.count
        while totalWritten < count {
          let pointer = baseAddress.advanced(by: totalWritten)
          let remaining = count - totalWritten
          let written = Darwin.write(fileDescriptor, pointer, remaining)
          if written > 0 {
            totalWritten += written
          } else if written < 0 {
            let err = errno
            if err == EINTR {
              continue
            }
            if err == EAGAIN || err == EWOULDBLOCK {
              var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLOUT), revents: 0)
              let pollResult = Darwin.poll(&descriptor, 1, -1)
              if pollResult < 0 {
                if errno == EINTR {
                  continue
                }
                return false
              }
              if (descriptor.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                return false
              }
              continue
            }
            return false
          } else {
            return false
          }
        }
        return true
      }
      if !succeeded {
        isOpen = false
      }
      return succeeded
    }
  }

  /// Writes a single UTF-8 diagnostic line (appending `\n` if missing).
  @discardableResult
  public func writeLine(_ message: String) -> Bool {
    let terminated = message.hasSuffix("\n") ? message : message + "\n"
    return writeAll(Data(terminated.utf8))
  }
}

/// Entrypoint for `shaar mcp` stdio JSON-RPC server.
public enum AgentMCPCommand {
  private static let readChunkSize: Int = 65_536

  /// Parses CLI arguments and runs the MCP stdio loop, writing all diagnostics to `STDERR_FILENO`.
  public static func run(
    arguments: [String],
    serverVersion: String = "0.1.0",
    environment: [String: String] = ProcessInfo.processInfo.environment,
    inputFD: Int32 = STDIN_FILENO,
    outputFD: Int32 = STDOUT_FILENO,
    errorFD: Int32 = STDERR_FILENO,
    installSignalHandlers: Bool = true,
    execute: @escaping AgentMCPServer.ExecuteHandler
  ) async -> Int32 {
    let stderrWriter = POSIXFDWriter(fileDescriptor: errorFD)
    let options: AgentMCPOptions
    do {
      options = try AgentMCPOptions.parse(
        arguments,
        serverVersion: serverVersion,
        environment: environment
      )
    } catch let error as AgentMCPOptionsError {
      _ = stderrWriter.writeLine(error.message)
      if error == .helpRequested {
        return 0
      }
      return AgentExitCode.usageError.rawValue
    } catch {
      _ = stderrWriter.writeLine("shaar mcp: failed to parse arguments: \(error)")
      return AgentExitCode.usageError.rawValue
    }

    return await run(
      options: options,
      inputFD: inputFD,
      outputFD: outputFD,
      errorFD: errorFD,
      installSignalHandlers: installSignalHandlers,
      execute: execute
    )
  }

  /// Runs the MCP stdio loop with pre-parsed `options`.
  ///
  /// - Reads `inputFD` via buffered POSIX `read()`, splitting on `\n`, trimming optional `\r`,
  ///   and ignoring empty lines.
  /// - Writes NDJSON responses directly via serialized POSIX `write(outputFD, ...)`.
  /// - Writes all diagnostics exclusively to `errorFD` (`STDERR_FILENO`).
  /// - Exits `0` cleanly on EOF, `SIGTERM`, or `SIGINT`.
  public static func run(
    options: AgentMCPOptions,
    inputFD: Int32 = STDIN_FILENO,
    outputFD: Int32 = STDOUT_FILENO,
    errorFD: Int32 = STDERR_FILENO,
    installSignalHandlers: Bool = true,
    execute: @escaping AgentMCPServer.ExecuteHandler
  ) async -> Int32 {
    let stdoutWriter = POSIXFDWriter(fileDescriptor: outputFD)
    let stderrWriter = POSIXFDWriter(fileDescriptor: errorFD)

    _ = Darwin.fcntl(outputFD, F_SETNOSIGPIPE, 1)
    _ = Darwin.fcntl(errorFD, F_SETNOSIGPIPE, 1)
    SigpipeIgnoreRegistry.shared.acquire()

    if options.verbose {
      let profileDesc = options.profile != nil ? "pinned" : "unpinned"
      _ = stderrWriter.writeLine(
        "shaar mcp: starting (version=\(options.serverVersion), profile=\(profileDesc), readOnly=\(options.readOnly))"
      )
    }

    var wakePipeFDs: [Int32] = [-1, -1]
    guard Darwin.pipe(&wakePipeFDs) == 0 else {
      let pipeErrno = errno
      SigpipeIgnoreRegistry.shared.release()
      _ = stderrWriter.writeLine(
        "shaar mcp: failed to create shutdown wakeup pipe (errno=\(pipeErrno))")
      return AgentExitCode.internalError.rawValue
    }
    let wakeReadFD = wakePipeFDs[0]
    let wakeWriteFD = wakePipeFDs[1]
    configureNonBlockingCloExec(wakeReadFD)
    configureNonBlockingCloExec(wakeWriteFD)

    let shutdownSignal = ShutdownSignal(wakeWriteFD: wakeWriteFD)
    let brokenPipeCancel = CancelHook()

    let configuration = AgentMCPConfiguration(
      serverVersion: options.serverVersion,
      pinnedProfile: options.profile,
      readOnly: options.readOnly,
      filterMutatingToolsInReadOnly: true,
      maxLineBytes: options.maxLineBytes
    )

    let server = AgentMCPServer(
      configuration: configuration,
      send: { data in
        if !stdoutWriter.writeAll(data) {
          if options.verbose {
            _ = stderrWriter.writeLine(
              "shaar mcp: stdout write failed (broken pipe), shutting down")
          }
          shutdownSignal.trigger()
          brokenPipeCancel.fire()
        }
      },
      execute: execute
    )
    brokenPipeCancel.setHandler {
      Task { await server.cancelAllInFlightTasks() }
    }

    var signalQueue: DispatchQueue?
    var signalSources: [any DispatchSourceSignal] = []
    var signalCancelWaiters: [AsyncWaiter] = []
    var previousSignalActions: [(Int32, sig_t?)] = []

    if installSignalHandlers {
      let queue = DispatchQueue(label: "com.arcusis.shaar.mcp.signals")
      signalQueue = queue
      for signalNumber in [SIGTERM, SIGINT] {
        let oldHandler = Darwin.signal(signalNumber, SIG_IGN)
        if unsafeBitCast(oldHandler, to: Int.self) != unsafeBitCast(SIG_ERR, to: Int.self) {
          previousSignalActions.append((signalNumber, oldHandler))
        }

        let cancelWaiter = AsyncWaiter()
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: queue)
        source.setEventHandler {
          if options.verbose {
            _ = stderrWriter.writeLine("shaar mcp: received signal \(signalNumber), shutting down")
          }
          shutdownSignal.trigger()
          Task { await server.cancelAllInFlightTasks() }
        }
        source.setCancelHandler {
          cancelWaiter.signal()
        }
        source.resume()
        signalSources.append(source)
        signalCancelWaiters.append(cancelWaiter)
      }
    }

    let (stream, continuation) = AsyncStream<StdinEvent>.makeStream()
    let maxLineBytes = options.maxLineBytes
    let verbose = options.verbose
    let readerWaiter = AsyncWaiter()

    let readerQueue = DispatchQueue(label: "com.arcusis.shaar.mcp.stdin")
    readerQueue.async {
      defer { readerWaiter.signal() }
      readLoop(
        inputFD: inputFD,
        wakeReadFD: wakeReadFD,
        maxLineBytes: maxLineBytes,
        verbose: verbose,
        shutdownSignal: shutdownSignal,
        stderrWriter: stderrWriter,
        continuation: continuation
      )
    }

    let exitCode: Int32 = await withTaskCancellationHandler {
      for await event in stream {
        if shutdownSignal.isRequested {
          await server.cancelAllInFlightTasks()
          await server.waitForInFlightTasks()
          if options.verbose {
            _ = stderrWriter.writeLine("shaar mcp: shutdown complete")
          }
          return AgentExitCode.ok.rawValue
        }

        switch event {
        case .line(let lineData):
          await server.processStreamingLine(lineData)

        case .oversizedLine:
          await server.reportOversizedLine()

        case .eof:
          await server.waitForInFlightTasks()
          if options.verbose {
            _ = stderrWriter.writeLine("shaar mcp: EOF on stdin, exiting cleanly")
          }
          return AgentExitCode.ok.rawValue

        case .interrupted:
          await server.cancelAllInFlightTasks()
          await server.waitForInFlightTasks()
          if options.verbose {
            _ = stderrWriter.writeLine("shaar mcp: shutdown complete")
          }
          return AgentExitCode.ok.rawValue
        }
      }

      await server.waitForInFlightTasks()
      return AgentExitCode.ok.rawValue
    } onCancel: {
      shutdownSignal.trigger()
      Task { await server.cancelAllInFlightTasks() }
    }

    shutdownSignal.trigger()
    await readerWaiter.wait()
    for source in signalSources {
      source.cancel()
    }
    for waiter in signalCancelWaiters {
      await waiter.wait()
    }
    if let signalQueue {
      await drainDispatchQueue(signalQueue)
    }
    for (signalNumber, previousHandler) in previousSignalActions {
      _ = Darwin.signal(signalNumber, previousHandler)
    }
    SigpipeIgnoreRegistry.shared.release()
    shutdownSignal.closeWriteEnd()
    _ = Darwin.close(wakeReadFD)
    return exitCode
  }

  // MARK: - Buffered POSIX Stdin Reader

  private final class SigpipeIgnoreRegistry: Sendable {
    static let shared = SigpipeIgnoreRegistry()

    private struct State {
      var refCount: Int = 0
      var savedHandler: sig_t?
      var hasSavedHandler: Bool = false
    }

    private let state = Mutex<State>(State())

    func acquire() {
      state.withLock { current in
        if current.refCount == 0 {
          let oldHandler = Darwin.signal(SIGPIPE, SIG_IGN)
          if unsafeBitCast(oldHandler, to: Int.self) != unsafeBitCast(SIG_ERR, to: Int.self) {
            current.savedHandler = oldHandler
            current.hasSavedHandler = true
          }
        }
        current.refCount += 1
      }
    }

    func release() {
      state.withLock { current in
        guard current.refCount > 0 else { return }
        current.refCount -= 1
        if current.refCount == 0, current.hasSavedHandler {
          _ = Darwin.signal(SIGPIPE, current.savedHandler)
          current.savedHandler = nil
          current.hasSavedHandler = false
        }
      }
    }
  }

  private enum StdinEvent: Sendable {
    case line(Data)
    case oversizedLine
    case eof
    case interrupted
  }

  private final class CancelHook: Sendable {
    private let handler = Mutex<(@Sendable () -> Void)?>(nil)

    func setHandler(_ block: @escaping @Sendable () -> Void) {
      handler.withLock { $0 = block }
    }

    func fire() {
      let block = handler.withLock { $0 }
      block?()
    }
  }

  private final class AsyncWaiter: Sendable {
    private struct State {
      var finished: Bool = false
      var continuations: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex<State>(State())

    func signal() {
      let pending: [CheckedContinuation<Void, Never>] = state.withLock { current in
        current.finished = true
        let existing = current.continuations
        current.continuations.removeAll()
        return existing
      }
      for continuation in pending {
        continuation.resume()
      }
    }

    func wait() async {
      await withCheckedContinuation { continuation in
        let alreadyFinished: Bool = state.withLock { current in
          if current.finished {
            return true
          }
          current.continuations.append(continuation)
          return false
        }
        if alreadyFinished {
          continuation.resume()
        }
      }
    }
  }

  private static func drainDispatchQueue(_ queue: DispatchQueue) async {
    await withCheckedContinuation { continuation in
      queue.async {
        continuation.resume()
      }
    }
  }

  private final class ShutdownSignal: Sendable {
    private struct State {
      var requested: Bool = false
      var wakeWriteFD: Int32
    }

    private let state: Mutex<State>

    init(wakeWriteFD: Int32) {
      self.state = Mutex(State(requested: false, wakeWriteFD: wakeWriteFD))
    }

    var isRequested: Bool {
      state.withLock { $0.requested }
    }

    func trigger() {
      state.withLock { current in
        current.requested = true
        if current.wakeWriteFD >= 0 {
          var byte: UInt8 = 1
          _ = Darwin.write(current.wakeWriteFD, &byte, 1)
        }
      }
    }

    func closeWriteEnd() {
      state.withLock { current in
        if current.wakeWriteFD >= 0 {
          _ = Darwin.close(current.wakeWriteFD)
          current.wakeWriteFD = -1
        }
      }
    }
  }

  private static func configureNonBlockingCloExec(_ fd: Int32) {
    let statusFlags = Darwin.fcntl(fd, F_GETFL)
    if statusFlags >= 0 {
      _ = Darwin.fcntl(fd, F_SETFL, statusFlags | O_NONBLOCK)
    }
    let descriptorFlags = Darwin.fcntl(fd, F_GETFD)
    if descriptorFlags >= 0 {
      _ = Darwin.fcntl(fd, F_SETFD, descriptorFlags | FD_CLOEXEC)
    }
  }

  private static func readLoop(
    inputFD: Int32,
    wakeReadFD: Int32,
    maxLineBytes: Int,
    verbose: Bool,
    shutdownSignal: ShutdownSignal,
    stderrWriter: POSIXFDWriter,
    continuation: AsyncStream<StdinEvent>.Continuation
  ) {
    var lineBuffer = Data()
    var oversizedLine = false
    var chunk = [UInt8](repeating: 0, count: readChunkSize)

    func emitBufferedLine() {
      if oversizedLine {
        oversizedLine = false
        lineBuffer.removeAll(keepingCapacity: true)
        continuation.yield(.oversizedLine)
        return
      }
      if lineBuffer.last == 0x0D {  // '\r'
        lineBuffer.removeLast()
      }
      if !lineBuffer.isEmpty {
        continuation.yield(.line(lineBuffer))
      }
      lineBuffer.removeAll(keepingCapacity: true)
    }

    while !shutdownSignal.isRequested {
      var pollDescriptors = [
        pollfd(fd: inputFD, events: Int16(POLLIN), revents: 0),
        pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
      ]
      let pollResult = Darwin.poll(&pollDescriptors, nfds_t(pollDescriptors.count), -1)
      if pollResult < 0 {
        if errno == EINTR {
          continue
        }
        if verbose {
          _ = stderrWriter.writeLine("shaar mcp: poll error (errno=\(errno))")
        }
        break
      }

      if (pollDescriptors[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0
        || shutdownSignal.isRequested
      {
        continuation.yield(.interrupted)
        continuation.finish()
        return
      }

      let inputEvents = pollDescriptors[0].revents
      if (inputEvents & Int16(POLLNVAL)) != 0 {
        break
      }

      if (inputEvents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
        let bytesRead = chunk.withUnsafeMutableBytes { rawBuffer -> Int in
          guard let baseAddress = rawBuffer.baseAddress else { return 0 }
          return Darwin.read(inputFD, baseAddress, rawBuffer.count)
        }

        if bytesRead > 0 {
          var startIndex = 0
          for idx in 0..<bytesRead {
            if chunk[idx] == 0x0A {  // '\n'
              let segmentCount = idx - startIndex
              if !oversizedLine && segmentCount > 0 {
                if lineBuffer.count + segmentCount > maxLineBytes + 1 {
                  oversizedLine = true
                  lineBuffer.removeAll(keepingCapacity: false)
                } else {
                  lineBuffer.append(contentsOf: chunk[startIndex..<idx])
                }
              }
              emitBufferedLine()
              startIndex = idx + 1
            }
          }

          if startIndex < bytesRead && !oversizedLine {
            let trailingCount = bytesRead - startIndex
            if lineBuffer.count + trailingCount > maxLineBytes + 1 {
              oversizedLine = true
              lineBuffer.removeAll(keepingCapacity: false)
            } else {
              lineBuffer.append(contentsOf: chunk[startIndex..<bytesRead])
            }
          }
        } else if bytesRead == 0 {
          // EOF on stdin: flush any trailing non-empty line before reporting EOF.
          if oversizedLine || !lineBuffer.isEmpty {
            emitBufferedLine()
          }
          continuation.yield(.eof)
          continuation.finish()
          return
        } else {
          let err = errno
          if err == EINTR || err == EAGAIN || err == EWOULDBLOCK {
            continue
          }
          if verbose {
            _ = stderrWriter.writeLine("shaar mcp: read error (errno=\(err))")
          }
          break
        }
      }
    }

    if shutdownSignal.isRequested {
      continuation.yield(.interrupted)
    } else {
      continuation.yield(.eof)
    }
    continuation.finish()
  }
}
