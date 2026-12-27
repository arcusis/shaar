// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import Testing

private final class DevToolsRequestRuntime: ARCShaarRuntime {
  @objc(shaarDevToolsOwnsTabID:profileID:windowID:)
  func owns(_ tab: String, profileID: String, windowID: String) -> Bool { true }
}

@Suite @MainActor
struct ChromiumDevToolsTests {
  @Test func rejectsInvalidRequestObjectsBeforeSubmitting() async {
    let runtime = DevToolsRequestRuntime()
    do {
      _ = try await runtime.pageRecordRequest(
        .open, payload: ["invalid": NSObject()], tabID: "t", profileID: "p", windowID: "w")
      Issue.record("Expected invalid JSON to be rejected.")
    } catch {
      #expect(error.localizedDescription == "Invalid DevTools request payload.")
    }
  }

  @Test(arguments: [16_383, 16_384, 16_385, 512_000])
  func decodesBorrowedBytesAndCompletesOnMain(size: Int) async throws {
    let reply = #"{"schemaVersion":1,"result":{"message":"hello"}}"#
    try await check(reply, size: size, expected: "hello")
  }

  @Test(arguments: [256, 32_768])
  func preservesBareEnvelopesAndRejectsMalformedReplies(size: Int) async throws {
    try await check(#"{"schemaVersion":1,"message":"bare"}"#, size: size, expected: "bare")
    for invalid in ["[1]", "{", #"{"schemaVersion":2}"#, "{}"] {
      try await check(invalid, size: size, expected: nil)
    }
  }

  private func check(_ json: String, size: Int, expected: String?) async throws {
    // Exercise the bridge's private decoder without loading Chromium or opening a tab.
    let selector = NSSelectorFromString("decodeDevToolsPayload:completion:")
    try #require(ARCShaarRuntime.responds(to: selector))
    let data = NSMutableData(data: Data(json.utf8))
    data.append(Data(repeating: 32, count: size - data.length))
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      var returned = false
      let completion: @convention(block) (NSDictionary?, NSError?) -> Void = { result, error in
        #expect(Thread.isMainThread)
        #expect(returned == (size > 16_384))
        if let expected {
          #expect(error == nil)
          #expect(result?["message"] as? String == expected)
        } else {
          #expect(result == nil)
          #expect(error?.localizedDescription == "DevTools returned an invalid reply.")
        }
        done.resume()
      }
      _ = ARCShaarRuntime.perform(selector, with: data, with: completion)
      returned = true
      data.resetBytes(in: NSRange(location: 0, length: size))
    }
  }
}
