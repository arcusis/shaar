// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import Synchronization

/// Something that happens while something else has its turn. It has a thread of its own, because it
/// waits there.
final class Meanwhile: Sendable {
  private struct State {
    var thread: thread_t?
    var result: Result<Void, any Error>?
  }

  private let state = Mutex(State())
  private let isDone = DispatchSemaphore(value: 0)

  /// Returns once `body` waits for somebody or is through. On a busy computer that can take any
  /// time, so macOS is asked what the thread does.
  init(_ body: @escaping @Sendable () throws -> Void) {
    Thread.detachNewThread { [self] in
      state.withLock { $0.thread = pthread_mach_thread_np(pthread_self()) }
      let result = Result(catching: body)
      state.withLock { $0.result = result }
      isDone.signal()
    }
    // It can also wait for a moment to read something that somebody else is just changing.
    var waits = 0
    while waits < 5 {
      usleep(2_000)
      let isWaiting = state.withLock { state in
        state.result != nil || state.thread.map(Self.isWaiting) ?? false
      }
      waits = isWaiting ? waits + 1 : 0
    }
  }

  /// `false` for a thread that could go on but has no processor.
  private static func isWaiting(_ thread: thread_t) -> Bool {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(
      MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
    let answer = withUnsafeMutablePointer(to: &info) { info in
      info.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
      }
    }
    return answer == KERN_SUCCESS && info.run_state == TH_STATE_WAITING
  }

  func finish() throws {
    isDone.wait()
    try state.withLock { $0.result }?.get()
  }
}
