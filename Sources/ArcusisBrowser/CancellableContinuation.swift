// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Bridges a callback-based operation with Swift task cancellation so the underlying
/// `CheckedContinuation` is resumed at most once, even if completion or cancellation
/// fires before `install(_:)` runs.
final class CancellableContinuation<Value: Sendable, Failure: Error>: @unchecked Sendable {
  private enum State {
    case waiting
    case installed(CheckedContinuation<Value, Failure>)
    case finished(Result<Value, Failure>)
  }

  private let lock = NSLock()
  private var state = State.waiting

  func install(_ continuation: CheckedContinuation<Value, Failure>) {
    lock.lock()
    let result: Result<Value, Failure>?
    switch state {
    case .waiting:
      state = .installed(continuation)
      result = nil
    case .installed:
      lock.unlock()
      preconditionFailure("A continuation can only be installed once.")
    case .finished(let finished):
      result = finished
    }
    lock.unlock()
    if let result { continuation.resume(with: result) }
  }

  func resume(with result: Result<Value, Failure>) {
    lock.lock()
    let continuation: CheckedContinuation<Value, Failure>?
    switch state {
    case .waiting:
      state = .finished(result)
      continuation = nil
    case .installed(let installed):
      state = .finished(result)
      continuation = installed
    case .finished:
      continuation = nil
    }
    lock.unlock()
    continuation?.resume(with: result)
  }

  func resume(returning value: Value) {
    resume(with: .success(value))
  }

  func resume(throwing error: Failure) {
    resume(with: .failure(error))
  }
}
