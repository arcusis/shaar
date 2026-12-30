// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Synchronization

/// Error thrown when a blocking socket operation offloaded from the Swift concurrency cooperative
/// pool does not complete within its time limit.
public struct AgentSocketTimeoutError: Error, CustomStringConvertible, Sendable {
  public let operation: String
  public let timeout: Duration
  public let file: String
  public let line: UInt

  public var description: String {
    "Timed out after \(timeout) waiting for \(operation) (\(file):\(line))"
  }
}

extension AgentSocket {
  private struct BlockingState<T: Sendable> {
    var continuation: CheckedContinuation<T, any Error>?
    var timer: (any DispatchSourceTimer)?
    var finished = false
  }

  /// Dedicated concurrent queue for blocking POSIX socket calls so they never occupy threads in
  /// the Swift concurrency cooperative pool.
  private static let blockingIOQueue = DispatchQueue(
    label: "com.arcusis.agent.blocking-io", qos: .utility, attributes: .concurrent)

  /// Runs a blocking operation off the Swift concurrency cooperative pool with a bounded timeout.
  /// If the timeout expires or the enclosing task is cancelled, `onTimeout` is invoked to unblock
  /// the worker thread (for example by shutting down the socket) and the call throws immediately.
  public static func runBlocking<T: Sendable>(
    timeout: Duration = .seconds(10),
    operation: String = #function,
    file: StaticString = #fileID,
    line: UInt = #line,
    onTimeout: (@Sendable () -> Void)? = nil,
    work: @escaping @Sendable () throws -> T
  ) async throws -> T {
    let state = Mutex(BlockingState<T>())
    let fileString = String(describing: file)

    let finish: @Sendable (Result<T, any Error>, Bool) -> Void = { result, triggerTimeout in
      let (won, continuation, timer) = state.withLock {
        state -> (Bool, CheckedContinuation<T, any Error>?, (any DispatchSourceTimer)?) in
        guard !state.finished else { return (false, nil, nil) }
        state.finished = true
        let current = state.continuation
        state.continuation = nil
        let activeTimer = state.timer
        state.timer = nil
        return (true, current, activeTimer)
      }
      guard won else { return }
      timer?.cancel()
      if triggerTimeout { onTimeout?() }
      continuation?.resume(with: result)
    }

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let shouldStart = state.withLock { state -> Bool in
          if state.finished { return false }
          if Task.isCancelled {
            state.finished = true
            return false
          }
          state.continuation = continuation
          return true
        }
        guard shouldStart else {
          onTimeout?()
          continuation.resume(throwing: CancellationError())
          return
        }

        let timer = DispatchSource.makeTimerSource(queue: blockingIOQueue)
        timer.setEventHandler {
          finish(
            .failure(
              AgentSocketTimeoutError(
                operation: operation, timeout: timeout, file: fileString, line: line)),
            true)
        }
        let nanoseconds =
          timeout.components.seconds * 1_000_000_000
          + timeout.components.attoseconds / 1_000_000_000
        let deadline = DispatchTime.now() + .nanoseconds(Int(clamping: max(0, nanoseconds)))
        timer.schedule(deadline: deadline)
        timer.activate()

        let shouldCancelTimer = state.withLock { state -> Bool in
          if state.finished { return true }
          state.timer = timer
          return false
        }
        if shouldCancelTimer {
          timer.cancel()
          return
        }

        blockingIOQueue.async {
          let result = Result { try work() }
          finish(result, false)
        }
      }
    } onCancel: {
      finish(.failure(CancellationError()), true)
    }
  }

  /// Reads one newline-delimited frame off the cooperative pool with a bounded timeout.
  public func readLineAsync(
    timeout: Duration = .seconds(10),
    file: StaticString = #fileID,
    line: UInt = #line,
    function: StaticString = #function
  ) async throws -> Data? {
    try await Self.runBlocking(
      timeout: timeout,
      operation: "AgentSocket.readLine in \(function)",
      file: file,
      line: line,
      onTimeout: { [self] in self.hangUp() },
      work: { [self] in self.readLine() })
  }

  /// Encodes and writes one frame off the cooperative pool with a bounded timeout.
  public func sendAsync(
    _ message: some Encodable & Sendable,
    timeout: Duration = .seconds(10),
    file: StaticString = #fileID,
    line: UInt = #line,
    function: StaticString = #function
  ) async throws -> Bool {
    try await Self.runBlocking(
      timeout: timeout,
      operation: "AgentSocket.send in \(function)",
      file: file,
      line: line,
      onTimeout: { [self] in self.hangUp() },
      work: { [self] in self.send(message) })
  }
}
