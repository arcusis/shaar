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

  @Test(arguments: [64, 16_383, 16_384, 16_385, 512_000])
  func decodesBorrowedBytesOffMainAndCompletesOnMain(size: Int) async throws {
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

  @Test func preservesStrictFIFOReplyOrderForLargeAndSmallPayloadsOnSameTab() async throws {
    let runtime = DevToolsRequestRuntime()
    let decodeSelector = NSSelectorFromString("decodeDevToolsPayload:forTabID:completion:")
    let forgetSelector = NSSelectorFromString("forgetDevToolsDecodeQueueForTabID:")
    try #require(runtime.responds(to: decodeSelector))
    try #require(runtime.responds(to: forgetSelector))
    typealias DecodeFn =
      @convention(c) (
        AnyObject, Selector, NSData, NSString, @convention(block) (NSDictionary?, NSError?) -> Void
      ) -> Void
    let decode = unsafeBitCast(runtime.method(for: decodeSelector), to: DecodeFn.self)

    // Interleave large JSON payloads (heavy to parse) with tiny payloads on the same tab.
    // A concurrent decode queue lets the small replies overtake the large ones; a per-tab
    // serial queue must deliver every completion on main in exact submission order.
    let tabID: NSString = "tab-fifo-order"
    let bigBlob = String(repeating: "x", count: 256_000)
    let count = 200
    var received: [Int] = []

    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      for index in 0..<count {
        let json: String
        if index % 8 == 0 {
          json = #"{"schemaVersion":1,"result":{"seq":\#(index),"pad":"\#(bigBlob)"}}"#
        } else {
          json = #"{"schemaVersion":1,"result":{"seq":\#(index)}}"#
        }
        let data = NSMutableData(data: Data(json.utf8))
        let completion: @convention(block) (NSDictionary?, NSError?) -> Void = { result, error in
          #expect(Thread.isMainThread)
          #expect(error == nil)
          if let seq = result?["seq"] as? Int {
            received.append(seq)
          }
          if received.count == count {
            done.resume()
          }
        }
        decode(runtime, decodeSelector, data, tabID, completion)
        data.resetBytes(in: NSRange(location: 0, length: data.length))
      }
    }

    #expect(received == Array(0..<count))
    _ = runtime.perform(forgetSelector, with: tabID)
  }

  @Test func deliversReplyWhileMainDispatchQueueSpinsNestedRunLoop() async throws {
    let runtime = DevToolsRequestRuntime()
    let decodeSelector = NSSelectorFromString("decodeDevToolsPayload:forTabID:completion:")
    let forgetSelector = NSSelectorFromString("forgetDevToolsDecodeQueueForTabID:")
    try #require(runtime.responds(to: decodeSelector))
    try #require(runtime.responds(to: forgetSelector))
    typealias DecodeFn =
      @convention(c) (
        AnyObject, Selector, NSData, NSString, @convention(block) (NSDictionary?, NSError?) -> Void
      ) -> Void
    let decode = unsafeBitCast(runtime.method(for: decodeSelector), to: DecodeFn.self)

    let tabID: NSString = "tab-nested-runloop"
    let payload = Data(#"{"schemaVersion":1,"result":{"message":"nested"}}"#.utf8)

    let (delivered, onMain, message, errorMessage) = await withCheckedContinuation {
      (done: CheckedContinuation<(Bool, Bool, String?, String?), Never>) in
      DispatchQueue.main.async {
        var finished = false
        var deliveredOnMain = false
        var deliveredMessage: String?
        var deliveredError: String?
        let data = NSMutableData(data: payload)
        let completion: @convention(block) (NSDictionary?, NSError?) -> Void = { result, error in
          deliveredOnMain = Thread.isMainThread
          deliveredMessage = result?["message"] as? String
          deliveredError = error?.localizedDescription
          finished = true
        }
        decode(runtime, decodeSelector, data, tabID, completion)
        data.resetBytes(in: NSRange(location: 0, length: data.length))

        let deadline = Date(timeIntervalSinceNow: 2.0)
        while !finished && deadline.timeIntervalSinceNow > 0 {
          CFRunLoopRunInMode(.defaultMode, 0.05, true)
        }
        _ = runtime.perform(forgetSelector, with: tabID)
        done.resume(returning: (finished, deliveredOnMain, deliveredMessage, deliveredError))
      }
    }

    #expect(delivered)
    #expect(onMain)
    #expect(message == "nested")
    #expect(errorMessage == nil)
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
        #expect(returned)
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
