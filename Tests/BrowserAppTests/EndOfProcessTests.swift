// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Darwin
import Testing

@Suite struct EndOfProcessTests {
  /// The process can end on another thread while the main thread still lets go of a runtime.
  @Test func aRuntimeMayGoAfterTheObjectsOfCPlusPlus() async {
    await #expect(processExitsWith: .success) { @MainActor in
      // The system goes backwards: what was made after this line is destroyed before it runs.
      try #require(atexit { lastRuntime = nil } == 0)
      lastRuntime = ARCShaarRuntime()
      // The first runtime that goes makes the list of open replies.
      _ = ARCShaarRuntime()
      exit(EXIT_SUCCESS)
    }
  }
}

private nonisolated(unsafe) var lastRuntime: ARCShaarRuntime?
