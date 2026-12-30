// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import ObjectiveC
import ShaarEngineC
import Testing

private typealias ShaarSubmitFn =
  @convention(c) (
    OpaquePointer?,
    shaar_scope,
    OpaquePointer?,
    OpaquePointer?,
    shaar_operation,
    shaar_bytes,
    shaar_request_id,
    shaar_reply_fn?,
    UnsafeMutableRawPointer?,
    UnsafeMutablePointer<shaar_error>?
  ) -> shaar_error_code

private struct SubmitInvocation {
  let operation: shaar_operation
  let requestID: shaar_request_id
  let replyFn: shaar_reply_fn?
  let replyContext: UnsafeMutableRawPointer?
}

private nonisolated(unsafe) var activeSubmitHandler: ((SubmitInvocation) -> shaar_error_code)?

private let fakeShaarSubmit: ShaarSubmitFn = {
  _, _, _, _, operation, _, requestID, replyFn, replyContext, _ in
  let invocation = SubmitInvocation(
    operation: operation,
    requestID: requestID,
    replyFn: replyFn,
    replyContext: replyContext)
  return activeSubmitHandler?(invocation) ?? SHAAR_NOT_READY
}

@Suite(.serialized) @MainActor
struct ChromiumBookmarkTreeBridgeTests {
  private let profileID = "9B2C6F57-6E0E-4D5B-9C36-2E7A1C0B4F11"

  @Test func chromiumVersionMatchesChromium159() {
    let runtime = ARCShaarRuntime()
    #expect(runtime.chromiumVersion == "159.0.8154.113")
  }

  @Test func goodBookmarkTreeArrivesOnMainThreadAndCopiesBytesBeforeCallbackReturns() async throws {
    let runtime = try configuredRuntime()
    defer { teardownRuntime(runtime) }

    let payload =
      #"{"bar":{"children":[{"id":"1","title":"Shaar","url":"https://shaar.example"}]},"other":{"children":[]}}"#
    activeSubmitHandler = { invocation in
      #expect(invocation.operation == SHAAR_OP_BOOKMARK_TREE)
      Self.deliverAndClobber(
        invocation, status: SHAAR_OK, errorMessage: nil, payloadJSON: payload)
      return SHAAR_OK
    }

    let outcome = await fetchBookmarks(runtime)
    #expect(outcome.onMainThread)
    #expect(outcome.error == nil)
    let tree = try #require(outcome.tree)
    let bar = try #require(tree["bar"] as? [String: Any])
    let children = try #require(bar["children"] as? [[String: Any]])
    #expect(children.count == 1)
    #expect(children.first?["title"] as? String == "Shaar")
    #expect(tree["other"] as? [String: Any] != nil)
  }

  @Test func tooLargeBookmarkTreeMapsToNSFileReadTooLargeErrorOnMainThread() async throws {
    let runtime = try configuredRuntime()
    defer { teardownRuntime(runtime) }

    activeSubmitHandler = { invocation in
      Self.deliverAndClobber(
        invocation, status: SHAAR_CHROMIUM_ERROR, errorMessage: "Bookmark tree exceeded limit",
        payloadJSON: #"{"tooLarge":true}"#)
      return SHAAR_OK
    }

    let outcome = await fetchBookmarks(runtime)
    #expect(outcome.onMainThread)
    #expect(outcome.tree == nil)
    let error = try #require(outcome.error as NSError?)
    #expect(error.domain == NSCocoaErrorDomain)
    #expect(error.code == NSFileReadTooLargeError)
  }

  @Test func brokenOrNonDictionaryBookmarkTreeJSONProducesErrorOnMainThread() async throws {
    let runtime = try configuredRuntime()
    defer { teardownRuntime(runtime) }

    for badPayload in ["{broken-json", "[1,2,3]"] {
      activeSubmitHandler = { invocation in
        Self.deliverAndClobber(
          invocation, status: SHAAR_OK, errorMessage: nil, payloadJSON: badPayload)
        return SHAAR_OK
      }

      let outcome = await fetchBookmarks(runtime)
      #expect(outcome.onMainThread)
      #expect(outcome.tree == nil)
      let error = try #require(outcome.error as NSError?)
      #expect(error.code != NSFileReadTooLargeError)
    }
  }

  @Test func plainFailureWithoutTooLargePreservesOriginalError() async throws {
    let runtime = try configuredRuntime()
    defer { teardownRuntime(runtime) }

    // Empty payload takes the synchronous failure path.
    activeSubmitHandler = { invocation in
      Self.deliverAndClobber(
        invocation, status: SHAAR_CHROMIUM_ERROR, errorMessage: "Profile store unavailable",
        payloadJSON: nil)
      return SHAAR_OK
    }
    let emptyPayloadOutcome = await fetchBookmarks(runtime)
    #expect(emptyPayloadOutcome.tree == nil)
    let emptyError = try #require(emptyPayloadOutcome.error as NSError?)
    #expect(emptyError.code != NSFileReadTooLargeError)
    #expect(emptyError.domain == "org.arcusis.shaar.engine")
    #expect(emptyError.code == Int(SHAAR_CHROMIUM_ERROR.rawValue))
    #expect(
      emptyError.userInfo[NSDebugDescriptionErrorKey] as? String == "Profile store unavailable")

    // Non-tooLarge JSON payload takes the async path and preserves the original failure.
    activeSubmitHandler = { invocation in
      Self.deliverAndClobber(
        invocation, status: SHAAR_CHROMIUM_ERROR, errorMessage: "Corrupt bookmark backend",
        payloadJSON: #"{"tooLarge":false}"#)
      return SHAAR_OK
    }
    let nonTooLargeOutcome = await fetchBookmarks(runtime)
    #expect(nonTooLargeOutcome.onMainThread)
    #expect(nonTooLargeOutcome.tree == nil)
    let nonTooLargeError = try #require(nonTooLargeOutcome.error as NSError?)
    #expect(nonTooLargeError.code != NSFileReadTooLargeError)
    #expect(nonTooLargeError.domain == "org.arcusis.shaar.engine")
    #expect(nonTooLargeError.code == Int(SHAAR_CHROMIUM_ERROR.rawValue))
    #expect(
      nonTooLargeError.userInfo[NSDebugDescriptionErrorKey] as? String == "Corrupt bookmark backend"
    )
  }

  @Test func profileOperationHandlesUnavailableEngineSyncRejectionAndNonBookmarkSuccess()
    async throws
  {
    // Unavailable engine returns an error immediately.
    let unconfigured = ARCShaarRuntime()
    let unavailable = await fetchBookmarks(unconfigured)
    #expect(unavailable.tree == nil)
    #expect(unavailable.error != nil)

    // Synchronous rejection from shaar_submit cleans up reply token and reports error.
    let runtime = try configuredRuntime()
    defer { teardownRuntime(runtime) }

    activeSubmitHandler = { _ in SHAAR_NOT_READY }
    let rejected = await fetchBookmarks(runtime)
    #expect(rejected.tree == nil)
    #expect(rejected.error != nil)

    // Non-bookmark profile operation succeeds through the standard reply path.
    activeSubmitHandler = { invocation in
      Self.deliverAndClobber(
        invocation, status: SHAAR_OK, errorMessage: nil,
        payloadJSON: #"{"applied":1,"skipped":0,"invalid":[]}"#)
      return SHAAR_OK
    }
    let mutationError = await applyBookmarkMutation(runtime)
    #expect(mutationError == nil)
  }

  // MARK: - Helpers

  private struct BookmarkOutcome: @unchecked Sendable {
    let tree: [String: Any]?
    let error: Error?
    let onMainThread: Bool
  }

  private func fetchBookmarks(_ runtime: ARCShaarRuntime) async -> BookmarkOutcome {
    await withCheckedContinuation { continuation in
      runtime.bookmarks(forProfileID: profileID) { tree, error in
        continuation.resume(
          returning: BookmarkOutcome(
            tree: tree as? [String: Any],
            error: error,
            onMainThread: Thread.isMainThread))
      }
    }
  }

  private func applyBookmarkMutation(_ runtime: ARCShaarRuntime) async -> Error? {
    await withCheckedContinuation { continuation in
      runtime.applyBookmarkOperation(
        ["action": "rename", "id": "1", "title": "Shaar"], profileID: profileID
      ) { error in
        continuation.resume(returning: error)
      }
    }
  }

  private func configuredRuntime() throws -> ARCShaarRuntime {
    let runtime = ARCShaarRuntime()
    let profiles = NSMutableDictionary()
    profiles[profileID] = NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 0x400)!)
    let profilesIvar = try #require(
      "_shaarProfiles".withCString { class_getInstanceVariable(ARCShaarRuntime.self, $0) })
    object_setIvar(runtime, profilesIvar, profiles)

    try setEnginePointer(runtime, UnsafeMutableRawPointer(bitPattern: 0x100))
    try setSubmitSymbol(runtime, fakeShaarSubmit)
    return runtime
  }

  private func teardownRuntime(_ runtime: ARCShaarRuntime) {
    activeSubmitHandler = nil
    try? setSubmitSymbol(runtime, nil)
    try? setEnginePointer(runtime, nil)
  }

  private func setEnginePointer(_ runtime: ARCShaarRuntime, _ pointer: UnsafeMutableRawPointer?)
    throws
  {
    let ivar = try #require(
      "_shaarEngine".withCString { class_getInstanceVariable(ARCShaarRuntime.self, $0) })
    let base = Unmanaged.passUnretained(runtime).toOpaque()
    base.advanced(by: ivar_getOffset(ivar))
      .assumingMemoryBound(to: UnsafeMutableRawPointer?.self).pointee = pointer
  }

  private func setSubmitSymbol(_ runtime: ARCShaarRuntime, _ fn: ShaarSubmitFn?) throws {
    let symbolsIvar = try #require(
      "_symbols".withCString { class_getInstanceVariable(ARCShaarRuntime.self, $0) })
    let nextIvar = try #require(
      "_shaarPrimaryWindowID".withCString { class_getInstanceVariable(ARCShaarRuntime.self, $0) })
    let symbolsOffset = ivar_getOffset(symbolsIvar)
    let symbolsSize = ivar_getOffset(nextIvar) - symbolsOffset
    let pointerStride = MemoryLayout<UnsafeRawPointer>.stride
    try #require(symbolsSize == 28 * pointerStride)
    let submitOffset = symbolsOffset + 27 * pointerStride
    let base = Unmanaged.passUnretained(runtime).toOpaque()
    base.advanced(by: submitOffset)
      .assumingMemoryBound(to: ShaarSubmitFn?.self).pointee = fn
  }

  private nonisolated static func deliverAndClobber(
    _ invocation: SubmitInvocation,
    status: shaar_error_code,
    errorMessage: String?,
    payloadJSON: String?
  ) {
    guard let replyFn = invocation.replyFn else { return }

    var payloadBuffer: UnsafeMutablePointer<CChar>?
    var payloadCount = 0
    if let payloadJSON {
      let bytes = Array(payloadJSON.utf8)
      payloadCount = bytes.count
      let buf = UnsafeMutablePointer<CChar>.allocate(capacity: max(bytes.count, 1))
      for (index, byte) in bytes.enumerated() {
        buf[index] = CChar(bitPattern: byte)
      }
      payloadBuffer = buf
    }

    var errorBuffer: UnsafeMutablePointer<CChar>?
    var errorCount = 0
    if let errorMessage {
      let bytes = Array(errorMessage.utf8)
      errorCount = bytes.count
      let buf = UnsafeMutablePointer<CChar>.allocate(capacity: max(bytes.count, 1))
      for (index, byte) in bytes.enumerated() {
        buf[index] = CChar(bitPattern: byte)
      }
      errorBuffer = buf
    }

    var result = shaar_result()
    result.size = UInt32(MemoryLayout<shaar_result>.size)
    result.request_id = invocation.requestID
    result.error.size = UInt32(MemoryLayout<shaar_error>.size)
    result.error.code = status
    if let errorBuffer {
      result.error.message = shaar_bytes(data: errorBuffer, size: errorCount)
    }
    if let payloadBuffer {
      result.payload_json = shaar_bytes(data: payloadBuffer, size: payloadCount)
    }

    replyFn(invocation.replyContext, &result)

    // Overwrite and free both buffers immediately after the reply callback returns so
    // any deferred consumer that failed to copy the ABI-borrowed bytes will read garbage.
    if let payloadBuffer {
      for index in 0..<max(payloadCount, 1) {
        payloadBuffer[index] = CChar(bitPattern: 0xFF)
      }
      payloadBuffer.deallocate()
    }
    if let errorBuffer {
      for index in 0..<max(errorCount, 1) {
        errorBuffer[index] = CChar(bitPattern: 0xFF)
      }
      errorBuffer.deallocate()
    }
  }
}
