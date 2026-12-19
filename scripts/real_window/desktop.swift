// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Real input and window state for the real-window tests, seen from outside the app.
// Every command prints JSON. See Notebook/Real_Window_Tests.md.

import AppKit
import ApplicationServices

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

func displayModes() -> [[String: Int]] {
  let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
  let modes = CGDisplayCopyAllDisplayModes(CGMainDisplayID(), options) as? [CGDisplayMode] ?? []
  return modes.map {
    [
      "width": $0.width, "height": $0.height, "pixelWidth": $0.pixelWidth,
      "pixelHeight": $0.pixelHeight,
    ]
  }
}

/// Front to back, as the window server orders them.
func windowList(onScreen: Bool) -> [[String: Any]] {
  let options: CGWindowListOption = onScreen ? [.optionOnScreenOnly] : [.optionAll]
  let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
  return list.compactMap { info in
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

func mouse(_ type: CGEventType, _ point: CGPoint, clicks: Int64 = 1) throws {
  let event = CGEvent(
    mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
  // After a shortcut with Control the event source still reports that key, which makes a right click.
  event?.flags = []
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

func click(_ point: CGPoint, count: Int) throws {
  try move(to: point)
  usleep(80_000)
  for number in 1...count {
    try mouse(.leftMouseDown, point, clicks: Int64(number))
    usleep(60_000)
    try mouse(.leftMouseUp, point, clicks: Int64(number))
    usleep(90_000)
  }
}

/// Holds the button down on the way, as a hand does, and rests before it lets go.
func drag(from start: CGPoint, to target: CGPoint, waitForRelease: Bool = false) throws {
  try move(to: start)
  usleep(200_000)
  try mouse(.leftMouseDown, start)
  usleep(400_000)
  for step in 1...40 {
    let part = Double(step) / 40
    try mouse(
      .leftMouseDragged,
      CGPoint(x: start.x + (target.x - start.x) * part, y: start.y + (target.y - start.y) * part))
    usleep(25_000)
  }
  // A hand is never quite still, and the target answers each movement before it accepts the drop.
  for step in 1...30 {
    try mouse(.leftMouseDragged, CGPoint(x: target.x + Double(step % 3), y: target.y))
    usleep(50_000)
  }
  if waitForRelease {
    setvbuf(stdout, nil, _IOLBF, 0)
    FileHandle.standardOutput.write(Data("held\n".utf8))
    _ = FileHandle.standardInput.readDataToEndOfFile()
  }
  try mouse(.leftMouseUp, target)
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

func modifierFlags(_ names: String) throws -> CGEventFlags {
  let known: [String: CGEventFlags] = [
    "cmd": .maskCommand, "shift": .maskShift, "ctrl": .maskControl, "alt": .maskAlternate,
  ]
  return try names.split(separator: "+").reduce(into: []) { flags, name in
    guard let flag = known[String(name)] else {
      throw Failure(description: "Unknown modifier \(name)")
    }
    flags.insert(flag)
  }
}

func pressKey(_ code: CGKeyCode, flags: CGEventFlags) throws {
  for down in [true, false] {
    let event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down)
    event?.flags = flags
    try post(event)
    usleep(50_000)
  }
  if !flags.isEmpty {
    // Clear sticky modifier flags on the HID event source so later clicks are not modified.
    let reset = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: false)
    reset?.type = .flagsChanged
    reset?.flags = []
    try post(reset)
    usleep(20_000)
  }
}

func type(_ text: String) throws {
  for character in text {
    let units = Array(String(character).utf16)
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: down)
      event?.flags = []
      event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      try post(event)
      usleep(12_000)
    }
  }
  // Give the HID event tap time to deliver the last keyUp before the event source is torn down.
  usleep(50_000)
}

// MARK: - Accessibility

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
  var value: AnyObject?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func frame(of element: AXUIElement) -> CGRect? {
  guard let value = attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else {
    return nil
  }
  var rect = CGRect.zero
  guard AXValueGetValue(value as! AXValue, .cgRect, &rect) else { return nil }
  // An element without a real place on screen has no frame that a test could click.
  return [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) ? rect : nil
}

func describe(_ element: AXUIElement) -> [String: Any] {
  var result: [String: Any] = [:]
  for (key, name) in [
    ("role", kAXRoleAttribute), ("subrole", kAXSubroleAttribute), ("title", kAXTitleAttribute),
    ("label", kAXDescriptionAttribute), ("identifier", kAXIdentifierAttribute),
  ] {
    if let text = attribute(element, name) as? String, !text.isEmpty { result[key] = text }
  }
  let value = attribute(element, kAXValueAttribute)
  if let text = value as? String, !text.isEmpty { result["value"] = String(text.prefix(300)) }
  for (key, name) in [
    ("focused", kAXFocusedAttribute), ("main", kAXMainAttribute), ("fullScreen", "AXFullScreen"),
    ("enabled", kAXEnabledAttribute), ("selected", kAXSelectedAttribute),
  ] {
    if let flag = attribute(element, name) as? Bool { result[key] = flag }
  }
  if let rect = frame(of: element) { result["frame"] = rectangle(rect) }
  return result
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
final class Watcher {
  private let pid: pid_t
  private let started = ProcessInfo.processInfo.systemUptime
  private var observer: AXObserver?
  private var previous: [Int: String] = [:]
  private var frontmost: pid_t = 0

  init(pid: pid_t) { self.pid = pid }

  func emit(_ event: String, _ details: [String: Any] = [:]) {
    var line = details
    line["event"] = event
    line["time"] = Date().timeIntervalSince1970
    try? printJSON(line)
  }

  func run() {
    watchWorkspace()
    watchAccessibility()
    Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.poll()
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
    for window in windowList(onScreen: true) {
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
    for id in previous.keys where !seen.contains(id) {
      previous[id] = nil
      emit("window left screen", ["id": id])
    }
  }

  private func report(_ id: Int, _ details: [String: Any]) {
    let frame = details["frame"] as? [String: Double] ?? [:]
    let place = ["x", "y", "width", "height"].map { frame[$0] ?? 0 }
    let state = "\(place)|\(details["layer"]!)|\(details["alpha"]!)|\(details["uncovered"]!)"
    guard previous[id] != state else { return }
    emit(previous[id] == nil ? "window on screen" : "window changed", details)
    previous[id] = state
  }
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
  case ("modifiers", 1): try printJSON(modifierState())
  case ("display-modes", 1): try printJSON(displayModes())
  case ("pid", 2):
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: arguments[1])
    try printJSON(running.map { Int($0.processIdentifier) })
  case ("windows", 1): try printJSON(windowList(onScreen: true))
  case ("all-windows", 1): try printJSON(windowList(onScreen: false))
  case ("move", 3): try move(to: CGPoint(x: number(arguments[1]), y: number(arguments[2])))
  case ("click", 4):
    try click(
      CGPoint(x: number(arguments[1]), y: number(arguments[2])), count: Int(number(arguments[3])))
  case ("button", 1):
    try printJSON(["down": CGEventSource.buttonState(.combinedSessionState, button: .left)])
  case ("release", 1):
    try mouse(.leftMouseUp, CGEvent(source: nil)?.location ?? .zero)
  case ("drag", 5):
    try drag(
      from: CGPoint(x: number(arguments[1]), y: number(arguments[2])),
      to: CGPoint(x: number(arguments[3]), y: number(arguments[4])))
  case ("drag", 6) where arguments[5] == "hold":
    try drag(
      from: CGPoint(x: number(arguments[1]), y: number(arguments[2])),
      to: CGPoint(x: number(arguments[3]), y: number(arguments[4])), waitForRelease: true)
  case ("scroll", 4):
    try scroll(
      at: CGPoint(x: number(arguments[1]), y: number(arguments[2])),
      pixels: Int(number(arguments[3])))
  case ("key", 3):
    try pressKey(CGKeyCode(number(arguments[1])), flags: modifierFlags(arguments[2]))
  case ("type", 2): try type(arguments[1])
  case ("tree", 3):
    var budget = 6000
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 5)
    try printJSON(tree(application, depth: Int(number(arguments[2])), budget: &budget))
  case ("tree", 4) where arguments[3] == "menu-bar":
    var budget = 6000
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 5)
    try printJSON(
      tree(application, depth: Int(number(arguments[2])), budget: &budget, includeMenuBar: true))
  case ("pixels", 4...) where arguments.count.isMultiple(of: 2):
    let values = try arguments.dropFirst(2).map(number)
    let points = stride(from: 0, to: values.count, by: 2).map {
      CGPoint(x: values[$0], y: values[$0 + 1])
    }
    try printJSON(pixels(in: arguments[1], at: points))
  case ("activate", 2):
    let application = NSRunningApplication(processIdentifier: try process(arguments[1]))
    try printJSON(["activated": application?.activate() ?? false])
  case ("keyboard-window", 2):
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 5)
    let window = attribute(application, kAXFocusedWindowAttribute)
    try printJSON(window.map { describe($0 as! AXUIElement) } ?? [:])
  case ("watch", 2):
    setvbuf(stdout, nil, _IOLBF, 0)
    Watcher(pid: try process(arguments[1])).run()
  default: throw Failure(description: "Unknown command: \(arguments.joined(separator: " "))")
  }
}

do {
  try run(Array(CommandLine.arguments.dropFirst()))
} catch {
  FileHandle.standardError.write(Data("\(error)\n".utf8))
  exit(1)
}
