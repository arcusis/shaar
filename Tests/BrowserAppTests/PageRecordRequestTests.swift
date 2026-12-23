// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Testing

@Suite @MainActor
struct PageRecordRequestTests {
  @Test(arguments: [ARCPageRecordOperation.open, .close, .responseBody])
  func aTabTheRuntimeDoesNotOwnIsRefused(operation: ARCPageRecordOperation) async {
    let runtime = ARCShaarRuntime()
    await #expect(throws: (any Error).self) {
      _ = try await runtime.pageRecordRequest(
        operation, payload: [:], tabID: "tab", profileID: "profile", windowID: "window")
    }
  }
}
