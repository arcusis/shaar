// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import ChromiumBridgeVerification
import ShaarEngineC
import XCTest

// The private bridge resolves this engine entry point by name. Accept only this fixture's
// handles and operation. Always complete accepted requests to release the reply token.
@_cdecl("shaar_submit")
public func submitPrivateDuckingFixture(
  engine: OpaquePointer?, scope: shaar_scope, window: OpaquePointer?, tab: OpaquePointer?,
  operation: shaar_operation, bytes: shaar_bytes, request: UInt64, reply: shaar_reply_fn?,
  context: UnsafeMutableRawPointer?, error: UnsafeMutablePointer<shaar_error>?
) -> shaar_error_code {
  guard engine == OpaquePointer(bitPattern: 0x4710),
    scope.private_session == OpaquePointer(bitPattern: 0x4711),
    window == OpaquePointer(bitPattern: 0x4712), tab == OpaquePointer(bitPattern: 0x4713),
    operation == SHAAR_OP_MEDIA_CONTROL, let data = bytes.data,
    let payload = try? JSONSerialization.jsonObject(with: Data(bytes: data, count: bytes.size))
      as? [String: Any],
    payload["schemaVersion"] as? Int == 1,
    payload["command"] as? UInt32 == SHAAR_MEDIA_SET_DUCKING.rawValue,
    let value = payload["value"] as? Double, let reply
  else { return SHAAR_INVALID_ARGUMENT }
  XCTAssertTrue(value == 0.1 || value == 1, "Unexpected private multiplier sent to the engine")
  var result = shaar_result()
  result.size = UInt32(MemoryLayout<shaar_result>.size)
  result.request_id = request
  reply(context, &result)
  return SHAAR_OK
}

private final class PrivateDuckingRuntime: ARCShaarRuntime {
  @objc(privateEngineHandle)
  func engine() -> OpaquePointer? { OpaquePointer(bitPattern: 0x4710) }

  @objc(privateProfileHandleForID:)
  func profile(_ id: String) -> OpaquePointer? {
    id == "profile" ? OpaquePointer(bitPattern: 0x4714) : nil
  }

  func installTab() throws {
    let state = ARCProbePrivateShaarStateForTesting(self)
    let contexts = try XCTUnwrap(state["contexts"] as? NSMutableDictionary)
    let windows = try XCTUnwrap(state["windows"] as? NSMutableDictionary)
    let tabs = try XCTUnwrap(state["tabs"] as? NSMutableDictionary)
    contexts["context"] =
      [
        "windows": ["window"], "sourceProfileID": "profile",
        "session": NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 0x4711)),
      ] as [String: Any]
    windows["window"] =
      [
        "tabs": ["tab"], "contextID": "context",
        "handle": NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 0x4712)),
      ] as [String: Any]
    tabs["tab"] = NSMutableDictionary(dictionary: [
      "contextID": "context", "windowID": "window",
      "handle": NSValue(pointer: UnsafeMutableRawPointer(bitPattern: 0x4713)),
    ])
  }

  func sendState(_ changes: [String: Any] = [:]) throws {
    let state: [String: Any] = [
      "playbackState": "playing", "tabMuted": false, "silent": false, "pageVolume": 1,
    ]
    let payload: NSDictionary = [
      "kind": "state_changed", "schemaVersion": 1,
      "state": state.merging(changes) { _, new in new },
    ]
    let selector = NSSelectorFromString("receivePrivateEvent:payload:")
    typealias Receive =
      @convention(c) (AnyObject, Selector, UnsafePointer<shaar_event>, NSDictionary) -> Void
    let receive = unsafeBitCast(try XCTUnwrap(method(for: selector)), to: Receive.self)
    let ids: [NSString] = ["profile", "context", "window", "tab"]
    try withExtendedLifetime(ids) {
      let bytes = try ids.map { shaar_bytes(data: try XCTUnwrap($0.utf8String), size: $0.length) }
      var event = shaar_event()
      event.size = UInt32(MemoryLayout<shaar_event>.size)
      event.kind = SHAAR_EVENT_MEDIA
      event.profile_id = bytes[0]
      event.session_id = bytes[1]
      event.window_id = bytes[2]
      event.tab_id = bytes[3]
      receive(self, selector, &event, payload)
    }
  }

  func set(
    _ gain: Double, tab: String = "tab", window: String = "window", context: String = "context"
  )
    -> Bool
  {
    setPrivateMediaDuckingMultiplier(gain, tabID: tab, windowID: window, contextID: context)
  }
}

@MainActor
final class PrivateDuckingBridgeTests: XCTestCase {
  func testOnlyAudiblePlaybackAllowsLoweringButResetSurvivesStopping() throws {
    let runtime = PrivateDuckingRuntime()
    try runtime.installTab()
    XCTAssertFalse(runtime.set(0.1))
    let inactive: [[String: Any]] = [
      ["playbackState": "paused"], ["tabMuted": true], ["silent": true], ["pageVolume": 0],
    ]
    for state in inactive {
      try runtime.sendState()
      XCTAssertTrue(runtime.set(0.1))
      try runtime.sendState(state)
      XCTAssertFalse(runtime.set(0.1))
      XCTAssertTrue(runtime.set(1))
    }
  }

  func testInvalidGainOrForeignHandleCannotControlPlayingPrivateTab() throws {
    let runtime = PrivateDuckingRuntime()
    try runtime.installTab()
    try runtime.sendState()
    XCTAssertTrue(runtime.set(0.1))
    for value in [-0.1, 1.1, Double.nan, Double.infinity, -Double.infinity] {
      XCTAssertFalse(runtime.set(value))
    }
    for value in [0.1, 1] {
      XCTAssertFalse(runtime.set(value, context: "other"))
      XCTAssertFalse(runtime.set(value, window: "other"))
      XCTAssertFalse(runtime.set(value, tab: "other"))
    }
  }
}
