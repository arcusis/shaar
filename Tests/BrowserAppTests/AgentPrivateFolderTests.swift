// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Synchronization
  import Testing

  @testable import ArcusisBrowser

  @Suite struct AgentPrivateFolderTests {
    private final class Place: Sendable {
      let root = URL(fileURLWithPath: "/private/tmp/shaar-lock-\(UUID().uuidString.prefix(8))")
      var file: URL { root.appendingPathComponent("lock") }

      deinit { try? FileManager.default.removeItem(at: root) }

      func lock(_ patience: Duration = .zero) throws -> FileHandle {
        try AgentPrivateFolder(at: root).lock("lock", patience: patience)
      }
    }

    private let place = Place()

    @Test func oneAtATimeHoldsTheLock() throws {
      let first = try place.lock()
      #expect(throws: AgentPrivateFolderError.failed(errno: EWOULDBLOCK)) { try place.lock() }
      try first.close()
      try place.lock().close()
    }

    /// Another program could otherwise block the lock for good with one byte.
    @Test func whatIsInTheFileOfTheLockDoesNotMatter() throws {
      try place.lock().close()
      try Data(repeating: 1, count: 1_000_000).write(to: place.file)
      try place.lock().close()
    }

    /// Whoever waited for it would otherwise hold the lock of a file that is gone, and the next one
    /// that of a new file.
    @Test func aFileThatWasDeletedMeanwhileLocksNobodyOut() throws {
      let first = try place.lock()
      let lock = Mutex<FileHandle?>(nil)
      try withExtendedLifetime(lock) {
        let second = Meanwhile { [place] in
          let file = try place.lock(.seconds(600))
          lock.withLock { $0 = file }
        }
        // The second one has the file open now and waits.
        try FileManager.default.removeItem(at: place.file)
        try first.close()
        try second.finish()
      }
      #expect(throws: AgentPrivateFolderError.failed(errno: EWOULDBLOCK)) { try place.lock() }
      try lock.withLock { $0 }?.close()
    }
  }
#endif
