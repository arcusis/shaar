// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

/// Serializes writes off the main thread and replaces snapshots that have not started yet.
///
/// Each write flushes to the storage device, which takes milliseconds, so ordinary changes never
/// wait for it. Deferred changes, such as rapid Space switches, also coalesce, but changes that
/// never pause are still written once per `maximumDelay`. A write that is due keeps its place in the
/// queue: on a busy Mac it can start late, and a change before that only replaces what it writes.
@MainActor
final class SnapshotSaveScheduler {
  private let queue: DispatchQueue
  private let deferredDelay: DispatchTimeInterval
  private let maximumDelay: DispatchTimeInterval
  /// When the oldest deferred change must be written, however many changes follow it.
  private var deadline: DispatchTime?
  /// From when on the pending write may start.
  private var due: DispatchTime?
  private var pending: DispatchWorkItem?
  private var pendingWrite: SnapshotWrite?
  private var pendingCompletion: (@MainActor @Sendable (String?) -> Void)?
  private var generation = 0

  init(
    deferredDelay: DispatchTimeInterval = .milliseconds(250),
    maximumDelay: DispatchTimeInterval = .seconds(2),
    queue: DispatchQueue = DispatchQueue(label: "browser.snapshot.persistence", qos: .utility)
  ) {
    self.deferredDelay = deferredDelay
    self.maximumDelay = maximumDelay
    self.queue = queue
  }

  func schedule(
    deferred: Bool = true,
    _ write: @escaping @Sendable () throws -> Void,
    completion: @escaping @MainActor @Sendable (String?) -> Void
  ) {
    let now = DispatchTime.now()
    if let due, now >= due, pendingWrite?.replace(with: write) == true {
      pendingCompletion = completion
      return
    }
    if pendingWrite?.hasStarted == true { deadline = nil }
    pending?.cancel()
    generation += 1
    let current = generation
    let snapshotWrite = SnapshotWrite(write)
    let item = Self.makeWork(snapshotWrite) { [weak self] failure in
      guard let self, self.generation == current else { return }
      let completion = self.pendingCompletion
      self.forgetPending()
      completion?(failure)
    }
    pending = item
    pendingWrite = snapshotWrite
    pendingCompletion = completion
    if deferred {
      let latest = deadline ?? now + maximumDelay
      let start = min(now + deferredDelay, latest)
      deadline = latest
      due = start
      queue.asyncAfter(deadline: start, execute: item)
    } else {
      deadline = nil
      due = now
      queue.async(execute: item)
    }
  }

  private func forgetPending() {
    pending = nil
    pendingWrite = nil
    pendingCompletion = nil
    deadline = nil
    due = nil
  }

  nonisolated private static func makeWork(
    _ write: SnapshotWrite,
    completion: @escaping @MainActor @Sendable (String?) -> Void
  ) -> DispatchWorkItem {
    DispatchWorkItem {
      let failure: String?
      do {
        try write.run()
        failure = nil
      } catch {
        failure = error.localizedDescription
      }
      Task { @MainActor in completion(failure) }
    }
  }

  /// Blocks until the latest scheduled snapshot is on disk, writing a delayed one immediately.
  func flush() throws {
    guard let pendingWrite else { return queue.sync {} }
    // An immediate item is already enqueued. Let it finish on the worker thread even
    // when the caller flushes before the queue starts it.
    if deadline == nil {
      queue.sync {}
    } else {
      pending?.cancel()
    }
    forgetPending()
    try queue.sync { try pendingWrite.run() }
  }

  func writeNow(_ write: @Sendable () throws -> Void) throws {
    pending?.cancel()
    forgetPending()
    generation += 1
    try queue.sync(execute: write)
  }

  /// Enqueues work that must survive a later snapshot replacing the pending save.
  func enqueue(_ work: @escaping @Sendable () -> Void) {
    // A later snapshot must not replace a queued write ahead of this checkpoint.
    due = nil
    queue.async(execute: work)
  }

  /// Changes other saved files between two writes. Unlike a write, a later change of the
  /// workspace does not replace it.
  func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result(catching: work)) }
    }
  }
}

/// One snapshot write that runs at most once, from its scheduled work item or from a flush.
/// Writing it twice would rotate the backup onto the same snapshot.
private final class SnapshotWrite: Sendable {
  private enum State {
    case waiting(@Sendable () throws -> Void)
    case started
    case ended(Result<Void, Error>)
  }

  private let state: Mutex<State>

  init(_ write: @escaping @Sendable () throws -> Void) { state = Mutex(.waiting(write)) }

  var hasStarted: Bool {
    state.withLock { if case .waiting = $0 { false } else { true } }
  }

  /// Whether the write had not started yet, so that it now writes this instead.
  func replace(with write: @escaping @Sendable () throws -> Void) -> Bool {
    state.withLock {
      guard case .waiting = $0 else { return false }
      $0 = .waiting(write)
      return true
    }
  }

  /// Runs on the queue of the scheduler only. The lock is free during the write, so no change waits for the disk.
  func run() throws {
    let previous = state.withLock { state in
      let previous = state
      if case .waiting = state { state = .started }
      return previous
    }
    switch previous {
    case .waiting(let write):
      let result = Result { try write() }
      state.withLock { $0 = .ended(result) }
      try result.get()
    case .started: break
    case .ended(let result): try result.get()
    }
  }
}
