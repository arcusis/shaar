// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import ChromiumBridge
import Foundation
import ObjectiveC
import ShaarEngineC
import Testing

/// The engine reports the end of a global extension install it ran on its own.
@Suite @MainActor struct SharedExtensionInstallEventTests {
  private let profileID = "9B2C6F57-6E0E-4D5B-9C36-2E7A1C0B4F11"
  private let extensionID = "nngceckbapebfimnlniiiahkandclblb"

  private struct Finished: Equatable {
    let profileID: String
    let extensionID: String
    let installed: Bool
  }

  @Test func completedAndFailedInstallsReachTheApp() {
    let runtime = ARCShaarRuntime()
    var received: [Finished] = []
    runtime.onSharedExtensionInstallFinished = { profile, extensionID, installed in
      received.append(Finished(profileID: profile, extensionID: extensionID, installed: installed))
    }
    send(runtime, payload: payload(kind: "installCompleted"))
    send(runtime, payload: payload(kind: "installFailed", reason: "download"))
    #expect(
      received == [
        Finished(profileID: profileID, extensionID: extensionID, installed: true),
        Finished(profileID: profileID, extensionID: extensionID, installed: false),
      ])
  }

  @Test func malformedOrForeignEventsAreIgnored() {
    let runtime = ARCShaarRuntime()
    var count = 0
    runtime.onSharedExtensionInstallFinished = { _, _, _ in count += 1 }
    var wrongVersion = payload(kind: "installCompleted")
    wrongVersion["schemaVersion"] = 2
    var wrongSource = payload(kind: "installCompleted")
    wrongSource["source"] = "webStore"
    var badID = payload(kind: "installCompleted")
    badID["extensionId"] = "not-an-extension-id"
    for event in [wrongVersion, wrongSource, badID, payload(kind: "installProgress")] {
      send(runtime, payload: event)
    }
    send(runtime, payload: payload(kind: "installCompleted"), profile: "")
    #expect(count == 0)
  }

  private func payload(kind: String, reason: String? = nil) -> [String: Any] {
    var payload: [String: Any] = [
      "schemaVersion": 1, "kind": kind, "source": "sharedHome", "extensionId": extensionID,
    ]
    payload["reason"] = reason
    return payload
  }

  private func send(_ runtime: ARCShaarRuntime, payload: [String: Any], profile: String? = nil) {
    let data = try! JSONSerialization.data(withJSONObject: payload)
    let profileBytes = Array((profile ?? profileID.lowercased()).utf8CString.dropLast())
    let selector = NSSelectorFromString("receiveEvent:")
    let method = class_getInstanceMethod(ARCShaarRuntime.self, selector)!
    typealias Receiver = @convention(c) (AnyObject, Selector, UnsafePointer<shaar_event>) -> Void
    let receive = unsafeBitCast(method_getImplementation(method), to: Receiver.self)
    data.withUnsafeBytes { bytes in
      profileBytes.withUnsafeBufferPointer { profileBuffer in
        var event = shaar_event()
        event.size = UInt32(MemoryLayout<shaar_event>.size)
        event.kind = SHAAR_EVENT_EXTENSION
        event.profile_id = shaar_bytes(data: profileBuffer.baseAddress, size: profileBuffer.count)
        event.payload_json = shaar_bytes(
          data: bytes.baseAddress!.assumingMemoryBound(to: CChar.self), size: data.count)
        receive(runtime, selector, &event)
      }
    }
  }
}
