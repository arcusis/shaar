// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Dispatch
import Foundation
import ShaarAgentProtocol
import Synchronization

/// Thread-safe, unbuffered POSIX file descriptor writer that loops on partial writes and `EINTR`,
/// and aborts promptly when an optional shutdown wakeup descriptor becomes readable.
public final class POSIXFDWriter: Sendable {
  private static let interruptibleChunkSize: Int = Int(PIPE_BUF)

  private let fileDescriptor: Int32
  private let shutdownWakeFD: Int32?
  private let isShutdown: (@Sendable () -> Bool)?
  private let openState = Mutex<Bool>(true)

  public init(
    fileDescriptor: Int32,
    shutdownWakeFD: Int32? = nil,
    isShutdown: (@Sendable () -> Bool)? = nil
  ) {
    self.fileDescriptor = fileDescriptor
    self.shutdownWakeFD = shutdownWakeFD
    self.isShutdown = isShutdown
  }

  /// Writes all bytes in `data` atomically with respect to concurrent callers.
  @discardableResult
  public func writeAll(_ data: Data) -> Bool {
    guard !data.isEmpty else { return true }
    return openState.withLock { isOpen in
      guard isOpen else { return false }
      if isShutdown?() == true {
        isOpen = false
        return false
      }
      let succeeded = data.withUnsafeBytes { rawBuffer -> Bool in
        guard let baseAddress = rawBuffer.baseAddress else { return true }
        var totalWritten = 0
        let count = rawBuffer.count
        while totalWritten < count {
          if isShutdown?() == true {
            return false
          }
          if let wakeFD = shutdownWakeFD, !waitUntilWritableOrShutdown(wakeFD: wakeFD) {
            return false
          }

          let pointer = baseAddress.advanced(by: totalWritten)
          let remaining = count - totalWritten
          let toWrite =
            shutdownWakeFD != nil ? min(remaining, Self.interruptibleChunkSize) : remaining
          let written = Darwin.write(fileDescriptor, pointer, toWrite)
          if written > 0 {
            totalWritten += written
          } else if written < 0 {
            let err = errno
            if err == EINTR {
              continue
            }
            if err == EAGAIN || err == EWOULDBLOCK {
              if let wakeFD = shutdownWakeFD {
                if !waitUntilWritableOrShutdown(wakeFD: wakeFD) {
                  return false
                }
                continue
              }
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

  private func waitUntilWritableOrShutdown(wakeFD: Int32) -> Bool {
    while true {
      if isShutdown?() == true {
        return false
      }
      var descriptors = [
        pollfd(fd: fileDescriptor, events: Int16(POLLOUT), revents: 0),
        pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0),
      ]
      let pollResult = Darwin.poll(&descriptors, nfds_t(descriptors.count), -1)
      if pollResult < 0 {
        if errno == EINTR {
          continue
        }
        return false
      }
      if (descriptors[1].revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL)) != 0
        || isShutdown?() == true
      {
        return false
      }
      if (descriptors[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
        return false
      }
      if (descriptors[0].revents & Int16(POLLOUT)) != 0 {
        return true
      }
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
  private static let maxBufferedStdinEvents: Int = 64

  /// Runs the MCP stdio loop with parsed `CLIMCPOptions`.
  ///
  /// - Reads `inputFD` via buffered POSIX `read()`, splitting on `\n`, trimming optional `\r`,
  ///   and ignoring empty lines with bounded stream backpressure.
  /// - Writes NDJSON responses directly via serialized POSIX `write(outputFD, ...)`, aborting
  ///   promptly on broken pipe or shutdown.
  /// - Writes all diagnostics exclusively to `errorFD` (`STDERR_FILENO`).
  /// - Exits `0` cleanly on EOF, `SIGTERM`, or `SIGINT`.
  public static func run(
    options: CLIMCPOptions = CLIMCPOptions(),
    serverVersion: String = "0.1.0",
    maxLineBytes: Int = AgentMCPConfiguration.defaultMaxLineBytes,
    inputFD: Int32 = STDIN_FILENO,
    outputFD: Int32 = STDOUT_FILENO,
    errorFD: Int32 = STDERR_FILENO,
    installSignalHandlers: Bool = true,
    execute: @escaping AgentMCPServer.ExecuteHandler
  ) async -> Int32 {
    let stderrWriter = POSIXFDWriter(fileDescriptor: errorFD)
    let effectiveMaxLineBytes = max(1, maxLineBytes)

    _ = Darwin.fcntl(outputFD, F_SETNOSIGPIPE, 1)
    _ = Darwin.fcntl(errorFD, F_SETNOSIGPIPE, 1)
    SignalIgnoreRegistry.shared.acquire(SIGPIPE)

    if options.verbose {
      let profileDesc = options.profileSelector != nil ? "pinned" : "unpinned"
      _ = stderrWriter.writeLine(
        "shaar mcp: starting (version=\(serverVersion), profile=\(profileDesc), readOnly=\(options.readOnly))"
      )
    }

    var wakePipeFDs: [Int32] = [-1, -1]
    guard Darwin.pipe(&wakePipeFDs) == 0 else {
      let pipeErrno = errno
      SignalIgnoreRegistry.shared.release(SIGPIPE)
      _ = stderrWriter.writeLine(
        "shaar mcp: failed to create shutdown wakeup pipe (errno=\(pipeErrno))")
      return AgentExitCode.internalError.rawValue
    }
    let wakeReadFD = wakePipeFDs[0]
    let wakeWriteFD = wakePipeFDs[1]
    configureNonBlockingCloExec(wakeReadFD)
    configureNonBlockingCloExec(wakeWriteFD)

    let eventGate = BoundedEventGate(capacity: maxBufferedStdinEvents)
    let shutdownWaiter = AsyncWaiter()
    let shutdownSignal = ShutdownSignal(
      wakeWriteFD: wakeWriteFD,
      eventGate: eventGate,
      shutdownWaiter: shutdownWaiter
    )
    let stdoutWriter = POSIXFDWriter(
      fileDescriptor: outputFD,
      shutdownWakeFD: wakeReadFD,
      isShutdown: { shutdownSignal.isRequested }
    )

    let configuration = AgentMCPConfiguration(
      serverVersion: serverVersion,
      pinnedProfile: options.profileSelector,
      readOnly: options.readOnly,
      maxLineBytes: effectiveMaxLineBytes
    )

    let server = AgentMCPServer(
      configuration: configuration,
      send: { data in
        if !stdoutWriter.writeAll(data) {
          if options.verbose && !shutdownSignal.isRequested {
            _ = stderrWriter.writeLine(
              "shaar mcp: stdout write failed (broken pipe), shutting down")
          }
          shutdownSignal.trigger()
        }
      },
      execute: execute
    )

    let cancelOnShutdownTask = Task<Void, Never> {
      await shutdownWaiter.wait()
      await server.cancelAllInFlightTasks()
    }

    var signalQueue: DispatchQueue?
    var signalSources: [any DispatchSourceSignal] = []
    var signalCancelWaiters: [AsyncWaiter] = []
    var acquiredSignals: [Int32] = []

    if installSignalHandlers {
      let queue = DispatchQueue(label: "com.arcusis.shaar.mcp.signals")
      signalQueue = queue
      for signalNumber in [SIGTERM, SIGINT] {
        SignalIgnoreRegistry.shared.acquire(signalNumber)
        acquiredSignals.append(signalNumber)

        let cancelWaiter = AsyncWaiter()
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: queue)
        source.setEventHandler {
          shutdownSignal.trigger()
          if options.verbose {
            _ = stderrWriter.writeLine("shaar mcp: received signal \(signalNumber), shutting down")
          }
        }
        source.setCancelHandler {
          cancelWaiter.signal()
        }
        source.resume()
        signalSources.append(source)
        signalCancelWaiters.append(cancelWaiter)
      }
    }

    let (stream, continuation) = AsyncStream<StdinEvent>.makeStream(
      bufferingPolicy: .bufferingOldest(maxBufferedStdinEvents + 2)
    )
    let verbose = options.verbose
    let readerWaiter = AsyncWaiter()

    let readerQueue = DispatchQueue(label: "com.arcusis.shaar.mcp.stdin")
    readerQueue.async {
      defer { readerWaiter.signal() }
      readLoop(
        inputFD: inputFD,
        wakeReadFD: wakeReadFD,
        maxLineBytes: effectiveMaxLineBytes,
        verbose: verbose,
        shutdownSignal: shutdownSignal,
        eventGate: eventGate,
        stderrWriter: stderrWriter,
        continuation: continuation
      )
    }

    let exitCode: Int32 = await withTaskCancellationHandler {
      for await event in stream {
        switch event {
        case .line, .oversizedLine:
          eventGate.release()
        case .eof, .interrupted:
          break
        }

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
    }

    shutdownSignal.trigger()
    await cancelOnShutdownTask.value
    await server.waitForInFlightTasks()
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
    for signalNumber in acquiredSignals {
      SignalIgnoreRegistry.shared.release(signalNumber)
    }
    SignalIgnoreRegistry.shared.release(SIGPIPE)
    shutdownSignal.closeWriteEnd()
    _ = Darwin.close(wakeReadFD)
    return exitCode
  }

  // MARK: - Buffered POSIX Stdin Reader & Signal Registry

  /// Refcounted, `Mutex`-guarded registry that installs `SIG_IGN` via `Darwin.sigaction` on the
  /// first acquirer for a signal and restores the full previous `sigaction` on the last release.
  private final class SignalIgnoreRegistry: Sendable {
    static let shared = SignalIgnoreRegistry()

    private struct Entry {
      var refCount: Int = 0
      var savedAction = sigaction()
      var hasSavedAction: Bool = false
    }

    private let entries = Mutex<[Int32: Entry]>([:])

    func acquire(_ signalNumber: Int32) {
      entries.withLock { table in
        var entry = table[signalNumber] ?? Entry()
        if entry.refCount == 0 {
          var ignoreAction = sigaction()
          ignoreAction.__sigaction_u.__sa_handler = SIG_IGN
          ignoreAction.sa_flags = 0
          var previousAction = sigaction()
          if sigaction(signalNumber, &ignoreAction, &previousAction) == 0 {
            entry.savedAction = previousAction
            entry.hasSavedAction = true
          }
        }
        entry.refCount += 1
        table[signalNumber] = entry
      }
    }

    func release(_ signalNumber: Int32) {
      entries.withLock { table in
        guard var entry = table[signalNumber], entry.refCount > 0 else { return }
        entry.refCount -= 1
        if entry.refCount == 0 {
          if entry.hasSavedAction {
            var restored = entry.savedAction
            _ = sigaction(signalNumber, &restored, nil)
          }
          table.removeValue(forKey: signalNumber)
        } else {
          table[signalNumber] = entry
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

  /// Bounded backpressure gate between the POSIX stdin reader thread and the async consumer.
  private final class BoundedEventGate: Sendable {
    private struct State {
      var available: Int
      var waiting: Int = 0
      var closed: Bool = false
    }

    private let state: Mutex<State>
    private let wakeSemaphore = DispatchSemaphore(value: 0)

    init(capacity: Int) {
      self.state = Mutex(State(available: max(1, capacity)))
    }

    func acquire() -> Bool {
      while true {
        let shouldWait: Bool? = state.withLock { current in
          if current.closed {
            return nil
          }
          if current.available > 0 {
            current.available -= 1
            return false
          }
          current.waiting += 1
          return true
        }
        guard let mustWait = shouldWait else {
          return false
        }
        if !mustWait {
          return true
        }
        wakeSemaphore.wait()
      }
    }

    func release() {
      let shouldSignal: Bool = state.withLock { current in
        current.available += 1
        if current.waiting > 0 {
          current.waiting -= 1
          return true
        }
        return false
      }
      if shouldSignal {
        wakeSemaphore.signal()
      }
    }

    func close() {
      let waitersToWake: Int = state.withLock { current in
        guard !current.closed else { return 0 }
        current.closed = true
        let count = current.waiting
        current.waiting = 0
        return count
      }
      for _ in 0..<waitersToWake {
        wakeSemaphore.signal()
      }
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
    private let eventGate: BoundedEventGate
    private let shutdownWaiter: AsyncWaiter

    init(
      wakeWriteFD: Int32,
      eventGate: BoundedEventGate,
      shutdownWaiter: AsyncWaiter
    ) {
      self.state = Mutex(State(requested: false, wakeWriteFD: wakeWriteFD))
      self.eventGate = eventGate
      self.shutdownWaiter = shutdownWaiter
    }

    var isRequested: Bool {
      state.withLock { $0.requested }
    }

    func trigger() {
      state.withLock { current in
        let firstTrigger = !current.requested
        current.requested = true
        if firstTrigger, current.wakeWriteFD >= 0 {
          var byte: UInt8 = 1
          _ = Darwin.write(current.wakeWriteFD, &byte, 1)
        }
      }
      eventGate.close()
      shutdownWaiter.signal()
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
    eventGate: BoundedEventGate,
    stderrWriter: POSIXFDWriter,
    continuation: AsyncStream<StdinEvent>.Continuation
  ) {
    let bufferedLimit = maxLineBytes < Int.max ? maxLineBytes + 1 : Int.max
    var lineBuffer = Data()
    var oversizedLine = false
    var chunk = [UInt8](repeating: 0, count: readChunkSize)

    func emitBufferedLine() -> Bool {
      if oversizedLine {
        oversizedLine = false
        lineBuffer.removeAll(keepingCapacity: true)
        guard eventGate.acquire() else { return false }
        continuation.yield(.oversizedLine)
        return true
      }
      if lineBuffer.last == 0x0D {  // '\r'
        lineBuffer.removeLast()
      }
      if lineBuffer.count > maxLineBytes {
        lineBuffer.removeAll(keepingCapacity: true)
        guard eventGate.acquire() else { return false }
        continuation.yield(.oversizedLine)
        return true
      }
      if !lineBuffer.isEmpty {
        let payload = lineBuffer
        lineBuffer.removeAll(keepingCapacity: true)
        guard eventGate.acquire() else { return false }
        continuation.yield(.line(payload))
        return true
      }
      lineBuffer.removeAll(keepingCapacity: true)
      return true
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
                if segmentCount > bufferedLimit - lineBuffer.count {
                  oversizedLine = true
                  lineBuffer.removeAll(keepingCapacity: false)
                } else {
                  lineBuffer.append(contentsOf: chunk[startIndex..<idx])
                }
              }
              if !emitBufferedLine() {
                continuation.yield(.interrupted)
                continuation.finish()
                return
              }
              startIndex = idx + 1
            }
          }

          if startIndex < bytesRead && !oversizedLine {
            let trailingCount = bytesRead - startIndex
            if trailingCount > bufferedLimit - lineBuffer.count {
              oversizedLine = true
              lineBuffer.removeAll(keepingCapacity: false)
            } else {
              lineBuffer.append(contentsOf: chunk[startIndex..<bytesRead])
            }
          }
        } else if bytesRead == 0 {
          // EOF on stdin: flush any trailing non-empty line before reporting EOF.
          if oversizedLine || !lineBuffer.isEmpty {
            if !emitBufferedLine() {
              continuation.yield(.interrupted)
              continuation.finish()
              return
            }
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
