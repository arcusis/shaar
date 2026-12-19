// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Prints one JSON line for each mouse button event that macOS delivers, with the window it goes to.

import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
let mask: CGEventMask =
  (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
let callback: CGEventTapCallBack = { _, type, event, _ in
  let line: [String: Any] = [
    "time": Date().timeIntervalSince1970, "type": type.rawValue, "x": event.location.x,
    "y": event.location.y,
    "window": event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent),
    "topWindow": event.getIntegerValueField(.mouseEventWindowUnderMousePointer),
    "frontmost": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
  ]
  if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) {
    FileHandle.standardOutput.write(data + Data("\n".utf8))
  }
  return Unmanaged.passUnretained(event)
}
guard
  let tap = CGEvent.tapCreate(
    tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
    eventsOfInterest: mask, callback: callback, userInfo: nil)
else { fatalError("macOS refused the event tap") }
print("{\"event\": \"listening\"}")
CFRunLoopAddSource(
  CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
RunLoop.main.run()
