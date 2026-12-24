// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserTestSupport
import Foundation
import Synchronization
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SnapshotSaveSchedulerTests {
  @Test func rapidSnapshotsCoalesceAndImmediateSaveSupersedesPending() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let scheduler = SnapshotSaveScheduler()
    for value in ["first", "second", "latest"] {
      scheduler.schedule(
        {
          let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
          try Data((previous + value).utf8).write(to: url)
        },
        completion: { _ in })
    }
    #expect(await eventually { (try? String(contentsOf: url, encoding: .utf8)) == "latest" })

    scheduler.schedule({ try Data("stale".utf8).write(to: url) }, completion: { _ in })
    try scheduler.writeNow { try Data("flushed".utf8).write(to: url) }
    try await Task.sleep(for: .milliseconds(350))
    #expect(try String(contentsOf: url, encoding: .utf8) == "flushed")
  }

  @Test func ordinaryWritesStartWithoutTheDeferredDelay() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let scheduler = SnapshotSaveScheduler(deferredDelay: .seconds(60))
    scheduler.schedule(
      deferred: false, { try Data("immediate".utf8).write(to: url) }, completion: { _ in })
    #expect(await eventually { FileManager.default.fileExists(atPath: url.path) })
  }

  @Test func changesThatNeverPauseAreStillWritten() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let scheduler = SnapshotSaveScheduler(
      deferredDelay: .seconds(60), maximumDelay: .milliseconds(50))
    var changes = 0
    let written = await eventually {
      changes += 1
      scheduler.schedule({ try Data("change".utf8).write(to: url) }, completion: { _ in })
      return FileManager.default.fileExists(atPath: url.path)
    }
    #expect(written)
    #expect(changes > 1)
  }

  /// A busy Mac starts a write some time after it was due. Changes in that time must not put it off again.
  @Test func changesDoNotPutOffAWriteThatIsDue() async throws {
    let queue = DispatchQueue(label: "test.snapshot")
    let scheduler = SnapshotSaveScheduler(
      deferredDelay: .seconds(60), maximumDelay: .milliseconds(500), queue: queue)
    let written = Mutex<[String]>([])
    var completed: [String] = []
    func change(_ name: String) {
      scheduler.schedule(
        { written.withLock { $0.append(name) } }, completion: { _ in completed.append(name) })
    }

    queue.suspend()
    change("first")
    try await Task.sleep(for: .milliseconds(600))
    for name in ["second", "third", "last"] { change(name) }
    queue.resume()
    queue.sync {}

    #expect(written.withLock { $0 } == ["last"])
    #expect(await eventually { completed == ["last"] })
  }

  @Test func aDeferredChangeDoesNotPutOffAnOrdinaryWrite() {
    let queue = DispatchQueue(label: "test.snapshot")
    let scheduler = SnapshotSaveScheduler(deferredDelay: .seconds(60), queue: queue)
    let written = Mutex<[String]>([])

    queue.suspend()
    scheduler.schedule(
      deferred: false, { written.withLock { $0.append("ordinary") } }, completion: { _ in })
    scheduler.schedule({ written.withLock { $0.append("deferred") } }, completion: { _ in })
    queue.resume()
    queue.sync {}

    #expect(written.withLock { $0 } == ["deferred"])
  }

  /// The change came too late for the write that runs, so it needs one of its own, but only one, and not at once.
  @Test func changesDuringAWriteLeadToOneMoreWrite() throws {
    let queue = DispatchQueue(label: "test.snapshot")
    let scheduler = SnapshotSaveScheduler(deferredDelay: .seconds(60), queue: queue)
    let written = Mutex<[String]>([])
    let started = DispatchSemaphore(value: 0)
    let end = DispatchSemaphore(value: 0)
    scheduler.schedule(
      deferred: false,
      {
        started.signal()
        end.wait()
        written.withLock { $0.append("first") }
      }, completion: { _ in })
    started.wait()
    for name in ["second", "third"] {
      scheduler.schedule({ written.withLock { $0.append(name) } }, completion: { _ in })
    }
    end.signal()
    queue.sync {}

    #expect(written.withLock { $0 } == ["first"])
    try scheduler.flush()
    #expect(written.withLock { $0 } == ["first", "third"])
  }

  @Test func flushNeverRepeatsAWriteThatAlreadyRan() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let scheduler = SnapshotSaveScheduler()
    scheduler.schedule(
      deferred: false,
      {
        let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try Data((previous + "once").utf8).write(to: url)
      }, completion: { _ in })
    #expect(await eventually { FileManager.default.fileExists(atPath: url.path) })
    try scheduler.flush()
    #expect(try String(contentsOf: url, encoding: .utf8) == "once")
  }

  @Test func flushWritesAPendingDeferredSnapshotBeforeReturning() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let scheduler = SnapshotSaveScheduler()
    scheduler.schedule({ try Data("deferred".utf8).write(to: url) }, completion: { _ in })
    #expect(!FileManager.default.fileExists(atPath: url.path))
    try scheduler.flush()
    #expect(try String(contentsOf: url, encoding: .utf8) == "deferred")
    try scheduler.flush()
  }
}
