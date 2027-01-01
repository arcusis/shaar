// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Real input and window state for the real-window tests, seen from outside the app.
// Every command prints JSON. See Notebook/Verification/Real_Window_Tests.md.

import AppKit
import ApplicationServices
import Carbon
import CoreAudio
import IOKit

struct Failure: Error, CustomStringConvertible { let description: String }

/// JSON has no infinity or NaN, and JSONSerialization ends the process on them. An app can report
/// either through accessibility, so they become text.
func encodable(_ value: Any) -> Any {
  switch value {
  case let object as [String: Any]: return object.mapValues(encodable)
  case let list as [Any]: return list.map(encodable)
  case let number as Double where !number.isFinite: return "\(number)"
  default: return value
  }
}

func printJSON(_ value: Any) throws {
  let data = try JSONSerialization.data(withJSONObject: encodable(value), options: [.sortedKeys])
  FileHandle.standardOutput.write(data + Data("\n".utf8))
}

func rectangle(_ rect: CGRect) -> [String: Double] {
  ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
}

// MARK: - Session and windows

func heldModifiers(_ flags: CGEventFlags) -> [String] {
  let checks: [(String, CGEventFlags)] = [
    ("alt", .maskAlternate), ("cmd", .maskCommand), ("ctrl", .maskControl), ("shift", .maskShift),
  ]
  return checks.compactMap { name, mask in flags.contains(mask) ? name : nil }
}

func modifierState() -> [String: [String]] {
  [
    "hid": heldModifiers(CGEventSource.flagsState(.hidSystemState)),
    "combined": heldModifiers(CGEventSource.flagsState(.combinedSessionState)),
  ]
}

func secureInputPIDFromConsoleUsers(_ property: Any?) -> Int? {
  guard let users = property as? [[String: Any]] else { return nil }
  let active = users.first { ($0["kCGSSessionOnConsoleKey"] as? Bool) == true } ?? users.first
  if let number = active?["kCGSSessionSecureInputPID"] as? NSNumber {
    return number.intValue
  }
  for user in users {
    if let number = user["kCGSSessionSecureInputPID"] as? NSNumber {
      return number.intValue
    }
  }
  return nil
}

func secureInputPID() -> Int? {
  let hid = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
  if hid != 0 {
    defer { IOObjectRelease(hid) }
    if let property = IORegistryEntryCreateCFProperty(
      hid, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
      let pid = secureInputPIDFromConsoleUsers(property)
    {
      return pid
    }
  }
  let root = IORegistryGetRootEntry(kIOMainPortDefault)
  if root != 0 {
    defer { IOObjectRelease(root) }
    if let property = IORegistryEntryCreateCFProperty(
      root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
      let pid = secureInputPIDFromConsoleUsers(property)
    {
      return pid
    }
  }
  let session = CGSessionCopyCurrentDictionary() as? [String: Any]
  return (session?["kCGSSessionSecureInputPID"] as? NSNumber)?.intValue
}

func autoFillPanelState() -> [String: Any] {
  let names: Set<String> = ["AutoFillPanelService", "LocalAuthenticationRemoteService"]
  let raw = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
  var windows: [[String: Any]] = []
  var pids: Set<Int> = []
  for item in raw {
    guard let owner = item[kCGWindowOwnerName as String] as? String, names.contains(owner) else {
      continue
    }
    let pid = (item[kCGWindowOwnerPID as String] as? NSNumber)?.intValue ?? 0
    if pid > 0 { pids.insert(pid) }
    var bounds = CGRect.zero
    if let dict = item[kCGWindowBounds as String] {
      CGRectMakeWithDictionaryRepresentation(dict as! CFDictionary, &bounds)
    }
    windows.append([
      "id": (item[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0,
      "pid": pid,
      "owner": owner,
      "layer": (item[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
      "onScreen": (item[kCGWindowIsOnscreen as String] as? Bool) ?? false,
      "frame": rectangle(bounds),
    ])
  }
  for app in NSWorkspace.shared.runningApplications {
    if let name = app.localizedName, names.contains(name) {
      pids.insert(Int(app.processIdentifier))
    }
  }
  return [
    "running": !pids.isEmpty,
    "pids": pids.sorted(),
    "windows": windows,
  ]
}

func secureInputState() -> [String: Any] {
  let front = NSWorkspace.shared.frontmostApplication
  return [
    "enabled": IsSecureEventInputEnabled(),
    "pid": secureInputPID() ?? NSNull(),
    "frontmost": front?.localizedName ?? "",
    "frontmostPID": front?.processIdentifier ?? 0,
    "autoFillPanel": autoFillPanelState(),
  ]
}

func sessionState() -> [String: Any] {
  let session = CGSessionCopyCurrentDictionary() as? [String: Any]
  let front = NSWorkspace.shared.frontmostApplication
  let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
  func quartz(_ rect: CGRect) -> [String: Double] {
    rectangle(
      CGRect(
        x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height))
  }
  return [
    "accessibility": AXIsProcessTrusted(),
    "screenCapture": CGPreflightScreenCaptureAccess(),
    "postEvents": CGPreflightPostEventAccess(),
    "hasSession": session != nil,
    "onConsole": session?["kCGSSessionOnConsoleKey"] as? Bool ?? false,
    "locked": session?["CGSSessionScreenIsLocked"] as? Bool ?? false,
    "separateSpaces": NSScreen.screensHaveSeparateSpaces,
    "screens": NSScreen.screens.map {
      [
        "frame": quartz($0.frame), "visible": quartz($0.visibleFrame),
        "scale": $0.backingScaleFactor,
      ]
    },
    "frontmost": front?.localizedName ?? "",
    "frontmostPID": front?.processIdentifier ?? 0,
    "modifiers": modifierState(),
  ]
}

/// Front to back, as the window server orders them.
func windowList(_ option: CGWindowListOption = .optionOnScreenOnly) -> [[String: Any]] {
  let list = CGWindowListCopyWindowInfo(option, kCGNullWindowID) as? [[String: Any]]
  return (list ?? []).compactMap { info in
    guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
      let frame = CGRect(dictionaryRepresentation: bounds)
    else { return nil }
    return [
      "id": info[kCGWindowNumber as String] as? Int ?? 0,
      "pid": info[kCGWindowOwnerPID as String] as? Int ?? 0,
      "owner": info[kCGWindowOwnerName as String] as? String ?? "",
      "title": info[kCGWindowName as String] as? String ?? "",
      "layer": info[kCGWindowLayer as String] as? Int ?? 0,
      "alpha": info[kCGWindowAlpha as String] as? Double ?? 1,
      "onScreen": info[kCGWindowIsOnscreen as String] as? Bool ?? false,
      "frame": rectangle(frame),
    ]
  }
}

// No public API says which Spaces exist, or to which of them a window belongs.
@_silgen_name("CGSMainConnectionID") func windowServerConnection() -> Int32
@_silgen_name("CGSCopyManagedDisplaySpaces")
func copyDisplaySpaces(_ connection: Int32) -> CFArray?
@_silgen_name("CGSCopySpacesForWindows")
func copySpaces(_ connection: Int32, _ mask: Int32, _ windows: CFArray) -> CFArray?

/// Every Space of every display, in the order of Mission Control.
func spaceList() -> [[String: Any]] {
  let fullscreenType = 4
  let displays = copyDisplaySpaces(windowServerConnection()) as? [[String: Any]] ?? []
  return displays.flatMap { display -> [[String: Any]] in
    let front = (display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int
    return (display["Spaces"] as? [[String: Any]] ?? []).map { space in
      let id = space["ManagedSpaceID"] as? Int ?? 0
      return [
        "id": id, "fullscreen": space["type"] as? Int == fullscreenType, "inFront": id == front,
      ]
    }
  }
}

/// The Spaces of a window, also of another app. A window that was never shown has none.
func windowSpaces(_ id: Int) -> [Int] {
  let everySpace: Int32 = 7
  return copySpaces(windowServerConnection(), everySpace, [id] as CFArray) as? [Int] ?? []
}

// MARK: - Sound

func audioAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
  AudioObjectPropertyAddress(
    mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain)
}

func audioNumber(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
  var address = audioAddress(selector)
  var value: UInt32 = 0
  var size = UInt32(MemoryLayout<UInt32>.size)
  let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
  return status == noErr ? value : nil
}

/// The programs that send sound to a device now. A program can send silence, but one that is muted
/// by itself sends nothing at all.
func soundingPrograms() throws -> [[String: Any]] {
  let system = AudioObjectID(kAudioObjectSystemObject)
  var address = audioAddress(kAudioHardwarePropertyProcessObjectList)
  var size: UInt32 = 0
  guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
    throw Failure(description: "macOS does not say which programs play sound")
  }
  var objects = [AudioObjectID](
    repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
  guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else {
    throw Failure(description: "macOS does not say which programs play sound")
  }
  return objects.compactMap { object in
    guard audioNumber(object, kAudioProcessPropertyIsRunningOutput) == 1,
      let number = audioNumber(object, kAudioProcessPropertyPID)
    else { return nil }
    let pid = pid_t(bitPattern: number)
    var path = [CChar](repeating: 0, count: 4096)
    let length = Int(proc_pidpath(pid, &path, UInt32(path.count)))
    let bytes = path.prefix(max(0, length)).map { UInt8(bitPattern: $0) }
    return ["pid": Int(pid), "path": String(decoding: bytes, as: UTF8.self)]
  }
}

/// sRGB values at points given in screen coordinates of a full-screen capture.
func pixels(in path: String, at points: [CGPoint]) throws -> [[Int]] {
  guard
    let image = NSImage(contentsOfFile: path)?.cgImage(
      forProposedRect: nil, context: nil, hints: nil),
    let screen = NSScreen.screens.first,
    let context = CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { throw Failure(description: "Cannot read the image \(path)") }
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
  let scaleX = Double(image.width) / screen.frame.width
  let scaleY = Double(image.height) / screen.frame.height
  return try points.map { point in
    let column = Int(point.x * scaleX)
    let row = Int(point.y * scaleY)
    guard column >= 0, column < image.width, row >= 0, row < image.height else {
      throw Failure(
        description:
          "Point (\(point.x), \(point.y)) is outside \(image.width)x\(image.height)")
    }
    let offset = (row * image.width + column) * 4
    return (0..<3).map { Int(bytes[offset + $0]) }
  }
}

// MARK: - Input

let eventSource = CGEventSource(stateID: .hidSystemState)

func post(_ event: CGEvent?) throws {
  guard let event else { throw Failure(description: "The system refused to create an input event") }
  event.post(tap: .cghidEventTap)
}

func mouse(
  _ type: CGEventType, _ point: CGPoint, clicks: Int64 = 1, flags: CGEventFlags = [],
  button: CGMouseButton = .left
) throws {
  let event = CGEvent(
    mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: button)
  // After a shortcut with Control the event source still reports that key, which makes a right click.
  event?.flags = flags
  event?.setIntegerValueField(.mouseEventClickState, value: clicks)
  try post(event)
}

/// Moves in small steps, as a hand does, so hover effects and tracking areas react.
func move(to target: CGPoint) throws {
  let start = CGEvent(source: nil)?.location ?? target
  for step in 1...12 {
    let part = Double(step) / 12
    try mouse(
      .mouseMoved,
      CGPoint(x: start.x + (target.x - start.x) * part, y: start.y + (target.y - start.y) * part))
    usleep(12_000)
  }
}

/// How often macOS counted the left button going down and up since login. The count of the session
/// includes events that reached it, so a click that does not raise it never arrived.
func clickCounts() -> [String: [String: UInt32]] {
  ["hid": clickCounts(.hidSystemState), "combined": clickCounts(.combinedSessionState)]
}

func clickCounts(_ state: CGEventSourceStateID) -> [String: UInt32] {
  [
    "down": CGEventSource.counterForEventType(state, eventType: .leftMouseDown),
    "up": CGEventSource.counterForEventType(state, eventType: .leftMouseUp),
  ]
}

/// Notes when each press ("down") and release ("up") was posted, and how many of them macOS counted.
/// Take one when the pointer is in place, right before the press.
final class ButtonRecord {
  private let before = clickCounts(.hidSystemState)
  private var posted: [String: [Double]] = ["down": [], "up": []]
  private var watch: ButtonWatch?

  /// Also notes what macOS says about the button from now on, until `finish()`.
  func watchButton() { watch = ButtonWatch() }

  func post(_ type: CGEventType, _ point: CGPoint, clicks: Int64 = 1) throws {
    try mouse(type, point, clicks: clicks)
    posted[type == .leftMouseDown ? "down" : "up"]?.append(Date().timeIntervalSince1970)
  }

  /// Waits up to one second for the counts, and no longer than they need.
  func finish() -> [String: Any] {
    let deadline = Date().addingTimeInterval(1)
    while !everythingCounted, Date() < deadline { usleep(10_000) }
    let result: [String: Any] = [
      "down": counted("down"), "up": counted("up"), "posted": posted,
    ]
    guard let watch else { return result }
    return result.merging(["button": watch.stop()]) { $1 }
  }

  private var everythingCounted: Bool {
    posted.allSatisfy { counted($0.key) >= $0.value.count }
  }

  private func counted(_ part: String) -> Int {
    Int(clickCounts(.hidSystemState)[part, default: 0] &- before[part, default: 0])
  }
}

/// Asks macOS every 5 ms whether the left button is down, in each way in which an app can ask, and
/// notes only when an answer changes. While a drag holds the button, no answer may say that it is up.
final class ButtonWatch {
  private var changes: [[String: Any]] = []
  private let stopping = DispatchSemaphore(value: 0)
  private let ended = DispatchSemaphore(value: 0)

  init() {
    Thread.detachNewThread { [self] in
      var last: [String: Bool] = [:]
      repeat {
        let now = [
          "hid": CGEventSource.buttonState(.hidSystemState, button: .left),
          "combined": CGEventSource.buttonState(.combinedSessionState, button: .left),
          "appKit": NSEvent.pressedMouseButtons & 1 != 0,
        ]
        if now != last { changes.append(["at": Date().timeIntervalSince1970, "down": now]) }
        last = now
      } while stopping.wait(timeout: .now() + 0.005) == .timedOut
      ended.signal()
    }
  }

  func stop() -> [[String: Any]] {
    stopping.signal()
    ended.wait()
    return changes
  }
}

func click(_ point: CGPoint, count: Int) throws -> [String: Any] {
  try move(to: point)
  usleep(80_000)
  let record = ButtonRecord()
  for number in 1...count {
    try record.post(.leftMouseDown, point, clicks: Int64(number))
    usleep(60_000)
    try record.post(.leftMouseUp, point, clicks: Int64(number))
    usleep(90_000)
  }
  return record.finish()
}

/// Lets go of the button where the pointer is.
func release() throws -> [String: Any] {
  let record = ButtonRecord()
  try record.post(.leftMouseUp, CGEvent(source: nil)?.location ?? .zero)
  return record.finish()
}

/// Waits with the pointer in place until a line arrives. Without one, it does not click.
func clickWhenTold(_ point: CGPoint) throws {
  try move(to: point)
  print("ready")
  fflush(stdout)
  guard readLine() != nil else { return }
  try mouse(.leftMouseDown, point)
  usleep(60_000)
  try mouse(.leftMouseUp, point)
}

func rightClick(_ point: CGPoint) throws {
  try move(to: point)
  usleep(80_000)
  try mouse(.rightMouseDown, point, button: .right)
  usleep(80_000)
  try mouse(.rightMouseUp, point, button: .right)
  usleep(80_000)
}

/// One click of either button that carries these modifier keys, as Command-click does.
func click(_ point: CGPoint, with flags: CGEventFlags, middle: Bool) throws {
  try move(to: point)
  usleep(80_000)
  let button: CGMouseButton = middle ? .center : .left
  try mouse(middle ? .otherMouseDown : .leftMouseDown, point, flags: flags, button: button)
  usleep(60_000)
  try mouse(middle ? .otherMouseUp : .leftMouseUp, point, flags: flags, button: button)
  usleep(90_000)
}

/// Holds a modifier key down during one click.
func click(_ point: CGPoint, holding modifier: CGEventFlags, key: CGKeyCode) throws {
  func press(down: Bool) throws {
    let event = CGEvent(keyboardEventSource: eventSource, virtualKey: key, keyDown: down)
    event?.type = .flagsChanged
    event?.flags = down ? modifier : []
    try post(event)
    usleep(80_000)
  }
  try move(to: point)
  try press(down: true)
  defer { try? press(down: false) }
  try mouse(.leftMouseDown, point, flags: modifier)
  usleep(60_000)
  try mouse(.leftMouseUp, point, flags: modifier)
  usleep(90_000)
}

/// Presses the key at the moment the button comes up, faster than two calls of this tool can.
func click(_ point: CGPoint, thenKey code: CGKeyCode, flags: CGEventFlags) throws {
  try move(to: point)
  usleep(80_000)
  try mouse(.leftMouseDown, point)
  usleep(60_000)
  try mouse(.leftMouseUp, point)
  try pressKey(code, flags: flags)
}

/// Moves in small steps with the button down.
func dragOn(from start: CGPoint, to target: CGPoint) throws {
  for step in 1...40 {
    let part = Double(step) / 40
    try mouse(
      .leftMouseDragged,
      CGPoint(x: start.x + (target.x - start.x) * part, y: start.y + (target.y - start.y) * part))
    usleep(25_000)
  }
}

/// Holds the button down on the way, as a hand does, and rests before it lets go. With `waitForRelease`
/// it rests until its input ends. For each line "x y" that it reads until then, it goes on to that place.
@discardableResult
func drag(
  from start: CGPoint, to target: CGPoint, waitForRelease: Bool = false
) throws -> ButtonRecord {
  try move(to: start)
  usleep(200_000)
  let record = ButtonRecord()
  record.watchButton()
  try record.post(.leftMouseDown, start)
  usleep(400_000)
  try dragOn(from: start, to: target)
  var place = target
  // A hand is never quite still, and the target answers each movement before it accepts the drop.
  for step in 1...30 {
    try mouse(.leftMouseDragged, CGPoint(x: target.x + Double(step % 3), y: target.y))
    usleep(50_000)
  }
  if waitForRelease {
    setvbuf(stdout, nil, _IOLBF, 0)
    FileHandle.standardOutput.write(Data("held\n".utf8))
    while let line = readLine() {
      let next = try line.split(separator: " ").map { try number(String($0)) }
      guard next.count == 2 else { throw Failure(description: "Not a place: \(line)") }
      try dragOn(from: place, to: CGPoint(x: next[0], y: next[1]))
      place = CGPoint(x: next[0], y: next[1])
      print("there")
      fflush(stdout)
    }
  }
  try record.post(.leftMouseUp, place)
  return record
}

/// Moves to and fro between two places for some seconds, with the button down or up, and lets go where it
/// began. Gives how many ms the app took each time to answer a small question. Its main thread answers,
/// so a long time is one in which the app could draw nothing either.
func timeAnswers(
  of pid: pid_t, from start: CGPoint, between places: (CGPoint, CGPoint), seconds: Double,
  held: Bool
) throws -> [Double] {
  let application = AXUIElementCreateApplication(pid)
  AXUIElementSetMessagingTimeout(application, 5)
  try move(to: start)
  if held { try mouse(.leftMouseDown, start) }
  usleep(400_000)
  let steps = Int(seconds / 0.016)
  let finished = DispatchSemaphore(value: 0)
  Thread.detachNewThread {
    for step in 0..<steps {
      let part = (1 - cos(Double(step) / 60 * .pi)) / 2
      let point = CGPoint(
        x: places.0.x + (places.1.x - places.0.x) * part,
        y: places.0.y + (places.1.y - places.0.y) * part)
      try? mouse(held ? .leftMouseDragged : .mouseMoved, point)
      usleep(16_000)
    }
    finished.signal()
  }
  var answers: [Double] = []
  while finished.wait(timeout: .now() + 0.004) == .timedOut {
    let asked = ProcessInfo.processInfo.systemUptime
    _ = attribute(application, kAXFocusedWindowAttribute)
    answers.append((ProcessInfo.processInfo.systemUptime - asked) * 1000)
  }
  if held {
    try dragOn(from: places.0, to: start)
    try mouse(.leftMouseUp, start)
  }
  return answers
}

/// Presses the key a moment after the drop, faster than two calls of this tool can. Gives the time of
/// both, on the clock that Python calls monotonic.
func drag(
  from start: CGPoint, to target: CGPoint, thenKey code: CGKeyCode, flags: CGEventFlags
) throws -> [String: Any] {
  let record = try drag(from: start, to: target)
  let released = ProcessInfo.processInfo.systemUptime
  usleep(100_000)
  let pressed = ProcessInfo.processInfo.systemUptime
  try pressKey(code, flags: flags)
  return ["released": released, "pressed": pressed, "macOS": record.finish()]
}

/// Notes every 50 ms for one second after the drop which of these buttons are selected.
func drag(
  from start: CGPoint, to target: CGPoint, watching labels: [String], of pid: pid_t
) throws -> [String: Any] {
  let watch = SelectionWatch(pid: pid, labels: labels)
  let record = try drag(from: start, to: target)
  let released = ProcessInfo.processInfo.systemUptime
  let samples = (0...20).map { number in
    let wait = released + Double(number) * 0.05 - ProcessInfo.processInfo.systemUptime
    if wait > 0 { usleep(UInt32(wait * 1_000_000)) }
    return watch.sample(since: released)
  }
  return ["released": released, "samples": samples, "macOS": record.finish()]
}

/// Turns the wheel over a point. A negative amount moves down the page.
func scroll(at point: CGPoint, pixels amount: Int) throws {
  try move(to: point)
  let step = 40
  for _ in 0..<(abs(amount) / step) {
    try post(
      CGEvent(
        scrollWheelEvent2Source: eventSource, units: .pixel, wheelCount: 1,
        wheel1: Int32(amount < 0 ? -step : step), wheel2: 0, wheel3: 0))
    usleep(16_000)
  }
}

/// One finger movement or glide step on a trackpad. macOS numbers the phases of the two differently.
func trackpadEvent(_ move: CGVector, phase: Int64 = 0, momentum: Int64 = 0) throws {
  let event = CGEvent(
    scrollWheelEvent2Source: eventSource, units: .pixel, wheelCount: 2, wheel1: Int32(move.dy),
    wheel2: Int32(move.dx), wheel3: 0)
  event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
  event?.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
  event?.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
  try post(event)
  usleep(12_000)
}

/// Moves two fingers over a point and lets the list glide on. Moves are written "dx:dy,dx:dy".
func trackpad(at point: CGPoint, gestures: [(fingers: String, glide: String)]) throws {
  func moves(_ text: String) throws -> [CGVector] {
    try text.split(separator: ",").map { step in
      let parts = try step.split(separator: ":").map { try number(String($0)) }
      guard parts.count == 2 else { throw Failure(description: "Unknown movement \(step)") }
      return CGVector(dx: parts[0], dy: parts[1])
    }
  }
  let (began, changed, ended): (Int64, Int64, Int64) = (1, 2, 4)
  let (glideBegan, glideChanged, glideEnded): (Int64, Int64, Int64) = (1, 2, 3)
  try move(to: point)
  for gesture in gestures {
    for (index, step) in try moves(gesture.fingers).enumerated() {
      try trackpadEvent(step, phase: index == 0 ? began : changed)
    }
    try trackpadEvent(.zero, phase: ended)
    let glide = try moves(gesture.glide)
    for (index, step) in glide.enumerated() {
      try trackpadEvent(step, momentum: index == 0 ? glideBegan : glideChanged)
    }
    if !glide.isEmpty { try trackpadEvent(.zero, momentum: glideEnded) }
  }
}

func modifierFlags(_ names: String) throws -> CGEventFlags {
  let known: [String: CGEventFlags] = [
    "cmd": .maskCommand, "shift": .maskShift, "ctrl": .maskControl, "alt": .maskAlternate,
    // Arrow keys carry this flag on a keyboard, and the Space shortcuts require it.
    "fn": .maskSecondaryFn,
  ]
  return try names.split(separator: "+").reduce(into: []) { flags, name in
    guard let flag = known[String(name)] else {
      throw Failure(description: "Unknown modifier \(name)")
    }
    flags.insert(flag)
  }
}

/// Start the clock at the shortcut, using the same uptime clock as Python's time.monotonic().
/// Keep sampling in this process so launching helpers under load cannot set the observed time.
func timeWindowClose(_ id: CGWindowID, key: CGKeyCode, flags: CGEventFlags) throws {
  let clock = ProcessInfo.processInfo
  var transparent: Double?
  func onScreen() throws -> Bool {
    guard let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
    else { throw Failure(description: "WindowServer did not return a window list") }
    guard let window = info.first(where: { ($0[kCGWindowNumber as String] as? CGWindowID) == id }),
      window[kCGWindowIsOnscreen as String] as? Bool == true
    else { return false }
    if transparent == nil, window[kCGWindowAlpha as String] as? Double == 0 {
      transparent = clock.systemUptime
    }
    return true
  }
  guard try onScreen(), transparent == nil else {
    throw Failure(description: "Window was gone before the shortcut")
  }
  var started = 0.0
  var gone: Double?
  var lastSeen = 0.0
  func sample() throws {
    guard gone == nil else { return }
    let requested = clock.systemUptime
    if try onScreen() { lastSeen = requested } else { gone = clock.systemUptime }
  }
  // Observe during key release too. Waiting for pressKey to return imposes a 120 ms floor.
  var failure: Error?
  try pressKey(
    key, flags: flags, beforeDown: { started = clock.systemUptime },
    pause: { duration in
      let until = clock.systemUptime + Double(duration) / 1_000_000
      while clock.systemUptime < until {
        if failure == nil {
          do { try sample() } catch { failure = error }
        }
        usleep(2_000)
      }
    })
  if let failure { throw failure }
  while gone == nil && clock.systemUptime - started < 60 {
    try sample()
    if gone == nil { usleep(2_000) }
  }
  var result: [String: Any] = ["started": started, "window": NSNull()]
  if let gone {
    result["gone"] = gone
    result["window"] = (gone - started) * 1000
    if lastSeen > 0 { result["lastSeen"] = lastSeen }
  }
  result["transparent"] = transparent
  try printJSON(result)
}

func pressKey(
  _ code: CGKeyCode, flags: CGEventFlags, beforeDown: () -> Void = {},
  pause: (UInt32) -> Void = { usleep($0) }
) throws {
  for down in [true, false] {
    let event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down)
    event?.flags = flags
    if down { beforeDown() }
    try post(event)
    pause(50_000)
  }
  if !flags.isEmpty {
    // Clear sticky modifier flags on the HID event source so later clicks are not modified.
    let reset = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: false)
    reset?.type = .flagsChanged
    reset?.flags = []
    try post(reset)
    pause(20_000)
  }
}

/// Presses the keys one after the other. A call of its own for each key would add an unknown wait.
func pressKeys(_ codes: [CGKeyCode], flags: CGEventFlags, pause milliseconds: Double) throws {
  for (index, code) in codes.enumerated() {
    if index > 0 { usleep(UInt32(milliseconds * 1000)) }
    try pressKey(code, flags: flags)
  }
}

/// Holds the modifier while the other keys are pressed in turn, and lets go of it at the end.
func hold(_ modifier: CGEventFlags, key: CGKeyCode, pressing codes: [CGKeyCode]) throws {
  func press(down: Bool) throws {
    let event = CGEvent(keyboardEventSource: eventSource, virtualKey: key, keyDown: down)
    event?.type = .flagsChanged
    event?.flags = down ? modifier : []
    try post(event)
    usleep(80_000)
  }
  try press(down: true)
  defer { try? press(down: false) }
  for code in codes {
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down)
      event?.flags = modifier
      try post(event)
      usleep(60_000)
    }
    usleep(200_000)
  }
}

/// How often macOS counted a key going down and up since login.
func keyCounts() -> (down: UInt32, up: UInt32) {
  (
    CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown),
    CGEventSource.counterForEventType(.hidSystemState, eventType: .keyUp)
  )
}

/// Tells how many letters macOS counted, and how long after the last one was sent.
func type(_ text: String, interval: Double? = nil) throws -> [String: Any] {
  let before = keyCounts()
  let start = Date().timeIntervalSince1970
  var deadline = ProcessInfo.processInfo.systemUptime
  for character in text {
    let units = Array(String(character).utf16)
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: down)
      event?.flags = []
      event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      try post(event)
      if let interval {
        deadline += interval / 2000
        let left = deadline - ProcessInfo.processInfo.systemUptime
        if left > 0 { usleep(useconds_t(left * 1_000_000)) }
      } else {
        usleep(12_000)
      }
    }
  }
  // Events that macOS has not taken yet can get lost when this tool ends, so it waits for them.
  let sent = Date()
  func counted() -> (down: Int, up: Int) {
    let now = keyCounts()
    return (Int(now.down &- before.down), Int(now.up &- before.up))
  }
  while min(counted().down, counted().up) < text.count, Date().timeIntervalSince(sent) < 1 {
    usleep(5_000)
  }
  let waited = Int(Date().timeIntervalSince(sent) * 1000)
  usleep(50_000)
  return [
    "letters": text.count, "down": counted().down, "up": counted().up, "ms": waited,
    "start": start, "end": sent.timeIntervalSince1970,
  ]
}

/// Presses a shortcut and types at once, faster than a person. A line break is the Return key,
/// and é is typed with the dead key of the US keyboard: Option-E, then E.
func pressAndType(
  _ code: CGKeyCode, flags: CGEventFlags, text: String, milliseconds: Double = 10
) throws {
  let half = useconds_t(milliseconds * 500)
  func press(_ code: CGKeyCode, _ flags: CGEventFlags, _ units: [UniChar] = []) throws {
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down)
      event?.flags = flags
      if !units.isEmpty {
        event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      }
      try post(event)
      usleep(half)
    }
  }
  try press(code, flags)
  let reset = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: false)
  reset?.type = .flagsChanged
  reset?.flags = []
  try post(reset)
  for character in text {
    if character == "\n" {
      try press(36, [])
    } else if character == "é" {
      try press(14, .maskAlternate)
      try press(14, [])
    } else {
      try press(0, [], Array(String(character).utf16))
    }
  }
  // Give the HID event tap time to deliver the last keyUp before the event source is torn down.
  usleep(200_000)
}

// MARK: - Accessibility

/// Questions that the app did not answer in time. What was read then is not the whole truth.
var unanswered = 0

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
  var value: AnyObject?
  let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
  if result == .cannotComplete { unanswered += 1 }
  return result == .success ? value : nil
}

func frame(of element: AXUIElement) -> CGRect? { rectangle(in: attribute(element, "AXFrame")) }

func rectangle(in value: AnyObject?) -> CGRect? {
  guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
  var rect = CGRect.zero
  guard AXValueGetValue(value as! AXValue, .cgRect, &rect) else { return nil }
  // An element without a real place on screen has no frame that a test could click.
  return [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) ? rect : nil
}

func describe(_ element: AXUIElement) -> [String: Any] { describe { attribute(element, $0) } }

func describe(_ attribute: (String) -> AnyObject?) -> [String: Any] {
  var result: [String: Any] = [:]
  for (key, name) in [
    ("role", kAXRoleAttribute), ("subrole", kAXSubroleAttribute), ("title", kAXTitleAttribute),
    ("label", kAXDescriptionAttribute), ("identifier", kAXIdentifierAttribute),
  ] {
    if let text = attribute(name) as? String, !text.isEmpty { result[key] = text }
  }
  // From macOS 27 on, SwiftUI gives the name of a menu button as its title, and the label names its picture.
  if #available(macOS 27, *), result["role"] as? String == kAXMenuButtonRole,
    let title = result["title"]
  {
    result["label"] = title
  }
  let value = attribute(kAXValueAttribute)
  if let text = value as? String, !text.isEmpty { result["value"] = String(text.prefix(300)) }
  for (key, name) in [
    ("focused", kAXFocusedAttribute), ("main", kAXMainAttribute), ("fullScreen", "AXFullScreen"),
    ("enabled", kAXEnabledAttribute), ("selected", kAXSelectedAttribute),
  ] {
    if let flag = attribute(name) as? Bool { result[key] = flag }
  }
  if let rect = rectangle(in: attribute("AXFrame")) { result["frame"] = rectangle(rect) }
  return result
}

// MARK: - Parts of a large tree

protocol ReadableElement {
  /// All these attributes with one question to the app, or nil when it does not answer.
  func values(_ names: [String]) -> [String: AnyObject]?
  func children(in value: AnyObject?) -> [Self]
}

struct AppElement: ReadableElement {
  let element: AXUIElement

  func values(_ names: [String]) -> [String: AnyObject]? {
    var found: CFArray?
    let result = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &found)
    guard result != .cannotComplete else { return nil }
    let pairs = zip(names, found as? [AnyObject] ?? []).filter { !Self.isError($0.1) }
    return Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, $0.1) })
  }

  func children(in value: AnyObject?) -> [AppElement] {
    (value as? [AXUIElement] ?? []).map(AppElement.init)
  }

  /// An attribute that the element does not have comes back as an error in the place of its value.
  private static func isError(_ value: AnyObject) -> Bool {
    CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .axError
  }
}

/// The windows, each with only those elements whose identifier or label starts in one of the wanted
/// ways.
///
/// An element costs one question, and `tree` needs about fifteen. Web pages, the menu bar and what
/// lies beside the window, such as the lists of far Spaces, are left out. The reading ends when the
/// app leaves three questions without an answer, or at the time limit, and says so.
struct PartsReader<Element: ReadableElement> {
  static var names: [String] {
    [
      kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
      kAXIdentifierAttribute, kAXValueAttribute, kAXFocusedAttribute, kAXMainAttribute,
      "AXFullScreen", kAXEnabledAttribute, kAXSelectedAttribute, "AXFrame", kAXChildrenAttribute,
    ]
  }

  let wanted: [String]
  let deadline: Date
  private(set) var asked = 0
  private(set) var unanswered = 0

  init(wanted: [String], seconds: TimeInterval) {
    self.wanted = wanted
    deadline = Date(timeIntervalSinceNow: seconds)
  }

  mutating func read(_ application: Element) -> [String: Any] {
    var windows: [[String: Any]] = []
    for window in application.children(in: ask(application)?[kAXChildrenAttribute]) {
      guard let values = ask(window), values[kAXRoleAttribute] as? String == kAXWindowRole else {
        continue
      }
      var shown = describe { values[$0] }
      shown["children"] = found(in: window, values, rectangle(in: values["AXFrame"]))
      windows.append(shown)
    }
    let whole = unanswered == 0 && Date() < deadline
    return ["children": windows, "asked": asked, "unanswered": unanswered, "whole": whole]
  }

  private mutating func ask(_ element: Element) -> [String: AnyObject]? {
    guard unanswered < 3, Date() < deadline else { return nil }
    asked += 1
    let values = element.values(Self.names)
    if values == nil { unanswered += 1 }
    return values
  }

  private mutating func found(
    in window: Element, _ values: [String: AnyObject], _ frame: CGRect?
  ) -> [[String: Any]] {
    var matches: [[String: Any]] = []
    var waiting = Array(window.children(in: values[kAXChildrenAttribute]).reversed())
    while let element = waiting.popLast() {
      guard let values = ask(element), values[kAXRoleAttribute] as? String != "AXWebArea" else {
        continue
      }
      if let frame, let place = rectangle(in: values["AXFrame"]), !place.isEmpty,
        !place.intersects(frame)
      {
        continue
      }
      let texts = [kAXIdentifierAttribute, kAXDescriptionAttribute, kAXTitleAttribute]
        .map { values[$0] as? String ?? "" }
      if wanted.contains(where: { start in texts.contains { $0.hasPrefix(start) } }) {
        matches.append(describe { values[$0] })
      }
      waiting += element.children(in: values[kAXChildrenAttribute]).reversed()
    }
    return matches
  }
}

/// A window made up in memory, with the lists of many Spaces side by side and a large web page.
/// It lets a test run the reading above without an app, also with one that stops answering.
final class MadeUpElement: ReadableElement {
  static var answers = Int.max
  private let attributes: [String: AnyObject]

  init(
    _ role: String, _ frame: CGRect, identifier: String = "", label: String = "",
    children: [MadeUpElement] = []
  ) {
    var place = frame
    attributes = [
      kAXRoleAttribute: role as NSString, kAXIdentifierAttribute: identifier as NSString,
      kAXDescriptionAttribute: label as NSString, "AXFrame": AXValueCreate(.cgRect, &place)!,
      kAXChildrenAttribute: children as NSArray,
    ]
  }

  func values(_ names: [String]) -> [String: AnyObject]? {
    guard Self.answers > 0 else { return nil }
    Self.answers -= 1
    return attributes.filter { names.contains($0.key) }
  }

  func children(in value: AnyObject?) -> [MadeUpElement] { value as? [MadeUpElement] ?? [] }

  static func app(spaces: Int, tabs: Int) -> MadeUpElement {
    let screen = CGRect(x: 0, y: 31, width: 1024, height: 677)
    let lists = (0..<spaces).map { space in
      let place = CGRect(x: 10 + 180 * space, y: 145, width: 180, height: 496)
      let rows = (0..<tabs).map { tab in
        MadeUpElement(
          kAXButtonRole, CGRect(x: place.minX, y: 151 + 38 * Double(tab), width: 180, height: 34),
          identifier: "row-\(space)-\(tab)", label: "Page \(space)-\(tab)")
      }
      let content = place.union(
        CGRect(x: place.minX, y: 151, width: 180, height: 38 * Double(tabs)))
      return MadeUpElement(
        kAXScrollAreaRole, place, children: [MadeUpElement(kAXGroupRole, content, children: rows)])
    }
    let words = (0..<5000).map { _ in
      MadeUpElement(kAXStaticTextRole, screen, identifier: "row-web")
    }
    let window = MadeUpElement(
      kAXWindowRole, screen,
      children: [
        MadeUpElement(
          kAXMenuButtonRole, CGRect(x: 9, y: 120, width: 86, height: 18), identifier: "header"),
        MadeUpElement(
          kAXGroupRole, CGRect(x: 10, y: 67, width: 180 * spaces, height: 631), children: lists),
        MadeUpElement("AXWebArea", screen, children: words),
      ])
    return MadeUpElement(
      kAXApplicationRole, screen,
      children: [MadeUpElement(kAXMenuBarRole, screen, children: words), window])
  }
}

/// Reads whether buttons are selected without going through all of the app's elements each time.
final class SelectionWatch {
  private let application: AXUIElement
  private var buttons: [String: AXUIElement] = [:]
  private let labels: [String]

  init(pid: pid_t, labels: [String]) {
    application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 5)
    self.labels = labels
    for label in labels { buttons[label] = find(label) }
  }

  /// Both times are in ms. They are far apart when the app was busy.
  func sample(since start: TimeInterval) -> [String: Any] {
    func now() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
    let asked = now()
    let found = labels.filter { label in
      if !isButton(buttons[label], label) { buttons[label] = find(label) }
      return buttons[label] != nil
    }
    let selected = found.filter { attribute(buttons[$0]!, kAXSelectedAttribute) as? Bool == true }
    return ["asked": asked, "answered": now(), "found": found, "selected": selected]
  }

  private func isButton(_ element: AXUIElement?, _ label: String) -> Bool {
    guard let element else { return false }
    return attribute(element, kAXDescriptionAttribute) as? String == label
      && attribute(element, kAXRoleAttribute) as? String == kAXButtonRole
  }

  private func find(_ label: String) -> AXUIElement? {
    var waiting = attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
    while let element = waiting.popLast() {
      if isButton(element, label) { return element }
      waiting += attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    return nil
  }
}

/// The app's windows with this frame, front to back.
func appWindows(of pid: pid_t, at wanted: CGRect) -> [AXUIElement] {
  let application = AXUIElementCreateApplication(pid)
  AXUIElementSetMessagingTimeout(application, 5)
  let windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
  return windows.filter { window in
    guard let rect = frame(of: window) else { return false }
    return abs(rect.minX - wanted.minX) <= 2 && abs(rect.minY - wanted.minY) <= 2
      && abs(rect.width - wanted.width) <= 2 && abs(rect.height - wanted.height) <= 2
  }
}

/// Brings the app's window with this frame to the front and gives it the keyboard. When several
/// windows share the frame it takes the one furthest back, because the front one is easy to reach.
func raiseWindow(of pid: pid_t, at wanted: CGRect) -> Bool {
  guard let match = appWindows(of: pid, at: wanted).last else { return false }
  AXUIElementSetAttributeValue(match, kAXMainAttribute as CFString, kCFBooleanTrue)
  return AXUIElementPerformAction(match, kAXRaiseAction as CFString) == .success
}

/// Moves the front one of the app's windows with this frame. The size comes first, so that it fits.
func placeWindow(of pid: pid_t, at current: CGRect, to target: CGRect) throws {
  var (origin, size) = (target.origin, target.size)
  guard let window = appWindows(of: pid, at: current).first,
    let newSize = AXValueCreate(.cgSize, &size), let newOrigin = AXValueCreate(.cgPoint, &origin)
  else { throw Failure(description: "The app has no window with this frame") }
  AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, newSize)
  AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, newOrigin)
}

/// Depth first. The budget stops a very large page from stalling the run.
func tree(
  _ element: AXUIElement, depth: Int, budget: inout Int, includeMenuBar: Bool = false
) -> [String: Any] {
  guard budget > 0 else { return [:] }
  budget -= 1
  var node = describe(element)
  guard depth > 0, budget > 0 else { return node }
  let rawChildren = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
  let children =
    includeMenuBar
    ? rawChildren
    : rawChildren.filter {
      (attribute($0, kAXRoleAttribute) as? String) != kAXMenuBarRole as String
    }
  if !children.isEmpty {
    if node["role"] as? String == kAXApplicationRole as String {
      let windows = children.filter {
        (attribute($0, kAXRoleAttribute) as? String) == kAXWindowRole as String
      }
      let perWindow = max(1000, budget / max(windows.count, 1))
      var described: [[String: Any]] = []
      for child in children {
        let role = attribute(child, kAXRoleAttribute) as? String
        var childBudget =
          role == kAXWindowRole as String
          ? perWindow : (role == kAXMenuBarRole as String ? 1500 : budget)
        let entry = tree(
          child, depth: depth - 1, budget: &childBudget, includeMenuBar: includeMenuBar)
        if !entry.isEmpty { described.append(entry) }
      }
      if !described.isEmpty { node["children"] = described }
    } else {
      let described = children.compactMap { child -> [String: Any]? in
        let entry = tree(child, depth: depth - 1, budget: &budget, includeMenuBar: includeMenuBar)
        return entry.isEmpty ? nil : entry
      }
      if !described.isEmpty { node["children"] = described }
    }
  }
  return node
}

// MARK: - Watching

/// Prints one JSON line for each thing macOS reports about the app and each change in its windows.
/// With `everywhere` it follows the Spaces too, and the app's windows that are not on the screen.
/// It then asks nothing through accessibility, because that slows the app.
final class Watcher {
  private let pid: pid_t
  private let everywhere: Bool
  private let started = ProcessInfo.processInfo.systemUptime
  private var observer: AXObserver?
  private var previous: [Int: String] = [:]
  private var previousSpaces = ""
  private var frontmost: pid_t = 0

  init(pid: pid_t, everywhere: Bool) {
    self.pid = pid
    self.everywhere = everywhere
  }

  func emit(_ event: String, _ details: [String: Any] = [:]) {
    var line = details
    line["event"] = event
    line["time"] = Date().timeIntervalSince1970
    try? printJSON(line)
  }

  func run() {
    setvbuf(stdout, nil, _IOLBF, 0)
    watchWorkspace()
    if everywhere { pollEverywhere() } else { watchAccessibility() }
    Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
      guard let self else { return }
      if everywhere { pollEverywhere() } else { poll() }
    }
    emit("watching", ["pid": Int(pid)])
    RunLoop.main.run()
  }

  private func watchWorkspace() {
    let center = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification,
      NSWorkspace.didDeactivateApplicationNotification,
      NSWorkspace.didLaunchApplicationNotification,
      NSWorkspace.didTerminateApplicationNotification,
    ] {
      center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        self?.emit(name.rawValue, ["app": app?.localizedName ?? ""])
      }
    }
  }

  private func watchAccessibility() {
    let callback: AXObserverCallback = { _, element, name, context in
      guard let context else { return }
      let watcher = Unmanaged<Watcher>.fromOpaque(context).takeUnretainedValue()
      watcher.emit(name as String, ["element": describe(element)])
    }
    var created: AXObserver?
    guard AXObserverCreate(pid, callback, &created) == .success, let created else {
      return emit("no accessibility observer")
    }
    observer = created
    let application = AXUIElementCreateApplication(pid)
    for name in [
      kAXApplicationActivatedNotification, kAXApplicationDeactivatedNotification,
      kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
      kAXWindowCreatedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
      kAXWindowMiniaturizedNotification,
    ] {
      AXObserverAddNotification(
        created, application, name as CFString, Unmanaged.passUnretained(self).toOpaque())
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
  }

  /// The share of a window that nothing opaque in front of it hides, on a coarse grid.
  private func uncovered(_ frame: CGRect, by front: [CGRect]) -> Double {
    let cells = 16
    var free = 0
    for row in 0..<cells {
      for column in 0..<cells {
        let point = CGPoint(
          x: frame.minX + frame.width * (Double(column) + 0.5) / Double(cells),
          y: frame.minY + frame.height * (Double(row) + 0.5) / Double(cells))
        if !front.contains(where: { $0.contains(point) }) { free += 1 }
      }
    }
    return Double(free) / Double(cells * cells)
  }

  private func poll() {
    var front: [CGRect] = []
    var seen: Set<Int> = []
    for window in windowList() {
      guard let id = window["id"] as? Int, let frame = window["frame"] as? [String: Double],
        let layer = window["layer"] as? Int, let owner = window["pid"] as? Int
      else { continue }
      let rect = CGRect(
        x: frame["x"]!, y: frame["y"]!, width: frame["width"]!, height: frame["height"]!)
      if owner == Int(pid) {
        seen.insert(id)
        let details: [String: Any] = [
          "id": id, "frame": frame, "layer": layer, "alpha": window["alpha"] ?? 1,
          "uncovered": uncovered(rect, by: front), "title": window["title"] ?? "",
        ]
        report(id, details)
      }
      // The Dock and the menu bar keep clear windows of their own in front of everything.
      if layer == 0, (window["alpha"] as? Double ?? 1) > 0.99 { front.append(rect) }
    }
    forget(allBut: seen, event: "window left screen")
  }

  private func pollEverywhere() {
    let spaces = spaceList()
    let state = spaces.map { "\($0["id"]!)|\($0["fullscreen"]!)|\($0["inFront"]!)" }.joined(
      separator: " ")
    if state != previousSpaces { emit("Spaces", ["spaces": spaces]) }
    previousSpaces = state
    var seen: Set<Int> = []
    for var window in windowList(.optionAll) where window["pid"] as? Int == Int(pid) {
      guard let id = window["id"] as? Int, let layer = window["layer"] as? Int else { continue }
      seen.insert(id)
      window["owner"] = nil
      // Each answer costs time, and only floating windows can be on several Spaces.
      if layer != 0 { window["spaces"] = windowSpaces(id) }
      report(id, window, first: "window exists")
    }
    forget(allBut: seen, event: "window closed")
  }

  private func forget(allBut seen: Set<Int>, event: String) {
    for id in previous.keys where !seen.contains(id) {
      previous[id] = nil
      emit(event, ["id": id])
    }
  }

  private func report(_ id: Int, _ details: [String: Any], first: String = "window on screen") {
    let frame = details["frame"] as? [String: Double] ?? [:]
    let place = ["x", "y", "width", "height"].map { frame[$0] ?? 0 }
    let rest = ["layer", "alpha", "uncovered", "onScreen", "spaces"].map {
      details[$0].map { "\($0)" } ?? ""
    }
    let state = "\(place)|" + rest.joined(separator: "|")
    guard previous[id] != state else { return }
    emit(previous[id] == nil ? first : "window changed", details)
    previous[id] = state
  }
}

// MARK: - Another app

/// macOS ignores the request while it still leaves the Space of another fullscreen window.
@MainActor
func enterFullscreen(_ window: NSWindow, attempts: Int) {
  guard attempts > 0, !window.styleMask.contains(.fullScreen) else { return }
  window.toggleFullScreen(nil)
  DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
    enterFullscreen(window, attempts: attempts - 1)
  }
}

@MainActor
func changeColours(of window: NSWindow, turn: Int = 0) {
  let colours = [(220, 30, 30), (30, 160, 30), (30, 30, 220)]
  let (red, green, blue) = colours[turn % colours.count]
  window.backgroundColor = NSColor(
    srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
  DispatchQueue.main.asyncAfter(deadline: .now() + 1) { changeColours(of: window, turn: turn + 1) }
}

/// A window of another app, in front of everything:
/// - cover: fills the screen and leaves the keyboard where it is;
/// - corner: a small window in the bottom right corner, to be clicked;
/// - left-corner: the same in the bottom left corner, clear of Get Started in setup;
/// - side: a right-half window with an editable text field, leaving the browser visible beside it;
/// - colours: the same as corner, and it changes its colour every second as moving.html does;
/// - space: a window in a fullscreen Space of its own, some time after it came to the front.
func showOtherApp(_ mode: String, fullscreenDelay: TimeInterval) throws {
  guard let screen = NSScreen.screens.first else { throw Failure(description: "No screen") }
  let app = NSApplication.shared
  app.setActivationPolicy(.regular)
  let frame: NSRect
  switch mode {
  case "corner", "colours":
    frame = NSRect(
      x: screen.visibleFrame.maxX - 260, y: screen.visibleFrame.minY, width: 260, height: 160)
  case "left-corner":
    frame = NSRect(
      x: screen.visibleFrame.minX, y: screen.visibleFrame.minY, width: 260, height: 160)
  case "side":
    let halfWidth = max(320, screen.visibleFrame.width / 2 - 20)
    frame = NSRect(
      x: screen.visibleFrame.maxX - halfWidth, y: screen.visibleFrame.minY + 20,
      width: halfWidth, height: max(240, screen.visibleFrame.height - 40))
  default:
    frame = screen.frame
  }
  // The round corners of an ordinary window would leave a little of the browser in view.
  let window = NSWindow(
    contentRect: frame,
    styleMask: mode == "cover" ? .borderless : [.titled, .resizable], backing: .buffered,
    defer: false)
  window.title = "Another app"
  window.backgroundColor = .systemTeal
  window.collectionBehavior = .fullScreenPrimary
  if mode == "colours" { DispatchQueue.main.async { changeColours(of: window) } }
  if mode == "side" {
    let field = NSTextField(
      frame: NSRect(x: 24, y: frame.height - 84, width: frame.width - 48, height: 28))
    field.placeholderString = "Other app input"
    field.setAccessibilityIdentifier("other-app-field")
    window.contentView?.addSubview(field)
    window.initialFirstResponder = field
    DispatchQueue.main.async {
      app.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(field)
    }
  } else {
    window.orderFrontRegardless()
    if mode == "space" {
      app.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
      DispatchQueue.main.asyncAfter(deadline: .now() + fullscreenDelay) {
        enterFullscreen(window, attempts: 4)
      }
    }
  }
  withExtendedLifetime(window) { app.run() }
}

// MARK: - Command line

func number(_ text: String) throws -> Double {
  guard let value = Double(text) else { throw Failure(description: "Not a number: \(text)") }
  return value
}

func process(_ text: String) throws -> pid_t { pid_t(try number(text)) }

func run(_ arguments: [String]) throws {
  switch (arguments.first, arguments.count) {
  case ("json-check", 1):
    let odd: [Double] = [.infinity, -.infinity, .nan, 1.5]
    try printJSON(["list": odd, "nested": [["frame": rectangle(.infinite), "flag": true]]])
  case ("session", 1): try printJSON(sessionState())
  case ("pointer", 1):
    let location = CGEvent(source: nil)?.location ?? .zero
    try printJSON(["x": location.x, "y": location.y])
  case ("modifiers", 1): try printJSON(modifierState())
  case ("reduce-motion", 1):
    try printJSON(["on": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion])
  case ("pid", 2):
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: arguments[1])
    try printJSON(running.map { Int($0.processIdentifier) })
  case ("windows", 1): try printJSON(windowList())
  case ("windows", 2) where arguments[1] == "everywhere": try printJSON(windowList(.optionAll))
  case ("spaces", 1): try printJSON(spaceList())
  case ("move", 3): try move(to: CGPoint(x: number(arguments[1]), y: number(arguments[2])))
  case ("click", 4):
    try printJSON(
      click(
        CGPoint(x: number(arguments[1]), y: number(arguments[2])), count: Int(number(arguments[3])))
    )
  case ("click-when-told", 3):
    try clickWhenTold(CGPoint(x: number(arguments[1]), y: number(arguments[2])))
  case ("right-click", 3):
    try rightClick(CGPoint(x: number(arguments[1]), y: number(arguments[2])))
  case ("shift-click", 3):
    try click(
      CGPoint(x: number(arguments[1]), y: number(arguments[2])), holding: .maskShift, key: 56)
  case ("command-click", 3):
    try click(
      CGPoint(x: number(arguments[1]), y: number(arguments[2])), holding: .maskCommand, key: 55)
  case ("click-with", 5):
    try click(
      CGPoint(x: number(arguments[1]), y: number(arguments[2])),
      with: modifierFlags(arguments[3]), middle: arguments[4] == "middle")
  case ("click-key", 5):
    try click(
      CGPoint(x: number(arguments[1]), y: number(arguments[2])),
      thenKey: CGKeyCode(number(arguments[3])), flags: modifierFlags(arguments[4]))
  case ("button", 1):
    try printJSON(["down": CGEventSource.buttonState(.combinedSessionState, button: .left)])
  case ("click-counts", 1):
    try printJSON(clickCounts())
  case ("release", 1):
    try printJSON(release())
  case ("drag", 5):
    try printJSON(
      drag(
        from: CGPoint(x: number(arguments[1]), y: number(arguments[2])),
        to: CGPoint(x: number(arguments[3]), y: number(arguments[4]))
      ).finish())
  case ("drag", 6) where arguments[5] == "hold":
    try printJSON(
      drag(
        from: CGPoint(x: number(arguments[1]), y: number(arguments[2])),
        to: CGPoint(x: number(arguments[3]), y: number(arguments[4])), waitForRelease: true
      ).finish())
  case ("drag-key", 7):
    try printJSON(
      drag(
        from: CGPoint(x: number(arguments[1]), y: number(arguments[2])),
        to: CGPoint(x: number(arguments[3]), y: number(arguments[4])),
        thenKey: CGKeyCode(number(arguments[5])), flags: modifierFlags(arguments[6])))
  case ("drag-watch", 7...):
    try printJSON(
      drag(
        from: CGPoint(x: number(arguments[1]), y: number(arguments[2])),
        to: CGPoint(x: number(arguments[3]), y: number(arguments[4])),
        watching: Array(arguments.dropFirst(6)), of: process(arguments[5])))
  case ("time-answers", 10):
    let values = try arguments[2...8].map(number)
    try printJSON(
      timeAnswers(
        of: process(arguments[1]), from: CGPoint(x: values[0], y: values[1]),
        between: (CGPoint(x: values[2], y: values[3]), CGPoint(x: values[4], y: values[5])),
        seconds: values[6], held: arguments[9] == "held"))
  case ("scroll", 4):
    try scroll(
      at: CGPoint(x: number(arguments[1]), y: number(arguments[2])),
      pixels: Int(number(arguments[3])))
  case ("trackpad", 5...) where !arguments.count.isMultiple(of: 2):
    try trackpad(
      at: CGPoint(x: number(arguments[1]), y: number(arguments[2])),
      gestures: stride(from: 3, to: arguments.count, by: 2).map {
        (arguments[$0], arguments[$0 + 1])
      })
  case ("time-window-close", 4):
    try timeWindowClose(
      CGWindowID(number(arguments[1])), key: CGKeyCode(number(arguments[2])),
      flags: modifierFlags(arguments[3]))
  case ("key", 3):
    try pressKey(CGKeyCode(number(arguments[1])), flags: modifierFlags(arguments[2]))
  case ("keys", 4...):
    try pressKeys(
      arguments.dropFirst(3).map { CGKeyCode(try number($0)) }, flags: modifierFlags(arguments[1]),
      pause: Double(number(arguments[2])))
  case ("press-and-type", 4):
    try pressAndType(
      CGKeyCode(number(arguments[1])), flags: modifierFlags(arguments[2]), text: arguments[3])
  case ("press-and-type", 5):
    try pressAndType(
      CGKeyCode(number(arguments[1])), flags: modifierFlags(arguments[2]), text: arguments[3],
      milliseconds: number(arguments[4]))
  case ("hold-control", 2...):
    try hold(
      .maskControl, key: 59, pressing: arguments.dropFirst().map { CGKeyCode(try number($0)) })
  case ("hold-command", 2...):
    try hold(
      .maskCommand, key: 55, pressing: arguments.dropFirst().map { CGKeyCode(try number($0)) })
  case ("type", 2): try printJSON(type(arguments[1]))
  case ("type", 3): try printJSON(type(arguments[1], interval: number(arguments[2])))
  case ("tree", 3):
    var budget = 6000
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 5)
    let read = try tree(application, depth: Int(number(arguments[2])), budget: &budget)
    try printJSON(read.merging(["unanswered": unanswered]) { $1 })
  case ("tree", 4) where arguments[3] == "menu-bar":
    var budget = 6000
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 5)
    let read = try tree(
      application, depth: Int(number(arguments[2])), budget: &budget, includeMenuBar: true)
    try printJSON(read.merging(["unanswered": unanswered]) { $1 })
  case ("parts", 3...):
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 5)
    var reader = PartsReader<AppElement>(wanted: Array(arguments.dropFirst(2)), seconds: 40)
    try printJSON(reader.read(AppElement(element: application)))
  case ("parts-check", 5...):
    MadeUpElement.answers = Int(try number(arguments[3]))
    var reader = PartsReader<MadeUpElement>(wanted: Array(arguments.dropFirst(4)), seconds: 40)
    try printJSON(
      reader.read(.app(spaces: Int(number(arguments[1])), tabs: Int(number(arguments[2])))))
  case ("answers", 2):
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 5)
    _ = attribute(application, kAXRoleAttribute)
    try printJSON(["answers": unanswered == 0])
  case ("sheet", 2):
    var budget = 6000
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 5)
    let windows = attribute(application, kAXChildrenAttribute) as? [AXUIElement] ?? []
    let sheet = windows.lazy
      .flatMap { attribute($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
      .first { (attribute($0, kAXRoleAttribute) as? String) == kAXSheetRole as String }
    try printJSON(sheet.map { tree($0, depth: 40, budget: &budget) } ?? [:])
  case ("pixels", 4...) where arguments.count.isMultiple(of: 2):
    let values = try arguments.dropFirst(2).map(number)
    let points = stride(from: 0, to: values.count, by: 2).map {
      CGPoint(x: values[$0], y: values[$0 + 1])
    }
    try printJSON(pixels(in: arguments[1], at: points))
  case ("sounding", 1): try printJSON(soundingPrograms())
  case ("secure-input", 1): try printJSON(secureInputState())
  case ("activate", 2):
    let application = NSRunningApplication(processIdentifier: try process(arguments[1]))
    try printJSON(["activated": application?.activate() ?? false])
  case ("keyboard-field", 2):
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 1)
    let field = attribute(application, kAXFocusedUIElementAttribute)
    try printJSON(field.map { describe($0 as! AXUIElement) } ?? [:])
  case ("keyboard-window", 2):
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 5)
    let window = attribute(application, kAXFocusedWindowAttribute)
    try printJSON(window.map { describe($0 as! AXUIElement) } ?? [:])
  case ("keyboard-state", 2):
    let pid = try process(arguments[1])
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 5)
    func window(_ name: String) -> [String: Any] {
      attribute(application, name).map { describe($0 as! AXUIElement) } ?? [:]
    }
    try printJSON([
      "frontmost": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
      "menuBar": NSWorkspace.shared.menuBarOwningApplication?.localizedName ?? "",
      "active": NSRunningApplication(processIdentifier: pid)?.isActive ?? false,
      "keyboardWindow": window(kAXFocusedWindowAttribute),
      "mainWindow": window(kAXMainWindowAttribute),
    ])
  case ("raise", 6):
    let values = try arguments.dropFirst(2).map(number)
    let wanted = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    try printJSON(["raised": raiseWindow(of: process(arguments[1]), at: wanted)])
  case ("place", 10):
    let values = try arguments.dropFirst(2).map(number)
    try placeWindow(
      of: process(arguments[1]),
      at: CGRect(x: values[0], y: values[1], width: values[2], height: values[3]),
      to: CGRect(x: values[4], y: values[5], width: values[6], height: values[7]))
  case ("other-app", 2): try showOtherApp(arguments[1], fullscreenDelay: 0.5)
  case ("other-app", 3):
    try showOtherApp(arguments[1], fullscreenDelay: number(arguments[2]) / 1000)
  case ("watch", 2): Watcher(pid: try process(arguments[1]), everywhere: false).run()
  case ("watch", 3) where arguments[2] == "everywhere":
    Watcher(pid: try process(arguments[1]), everywhere: true).run()
  default: throw Failure(description: "Unknown command: \(arguments.joined(separator: " "))")
  }
}

do {
  try run(Array(CommandLine.arguments.dropFirst()))
} catch {
  FileHandle.standardError.write(Data("\(error)\n".utf8))
  exit(1)
}
