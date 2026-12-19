// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Real input and window state for the real-window tests, seen from outside the app.
// Every command prints JSON. See Notebook/Real_Window_Tests.md.

import AppKit
import ApplicationServices
import Carbon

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

func sessionState() -> [String: Any] {
  let session = CGSessionCopyCurrentDictionary() as? [String: Any]
  let front = NSWorkspace.shared.frontmostApplication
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
        "frame": rectangle($0.frame), "visible": rectangle($0.visibleFrame),
        "scale": $0.backingScaleFactor,
      ]
    },
    "frontmost": front?.localizedName ?? "",
    "frontmostPID": front?.processIdentifier ?? 0,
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
  let scale = Double(image.width) / screen.frame.width
  return points.map { point in
    let column = min(max(Int(point.x * scale), 0), image.width - 1)
    let row = min(max(Int(point.y * scale), 0), image.height - 1)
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
}

/// A key with its modifiers pressed and released one by one, as on a keyboard. `pressKey` only marks
/// the key with the modifiers, so an app never sees them go down or up.
func pressChord(_ code: CGKeyCode, _ names: String) throws {
  let modifiers: [(name: String, code: CGKeyCode, flag: CGEventFlags)] = [
    ("fn", 63, .maskSecondaryFn), ("ctrl", 59, .maskControl), ("alt", 58, .maskAlternate),
    ("shift", 56, .maskShift), ("cmd", 55, .maskCommand),
  ]
  let wanted = Set(names.split(separator: "+").map(String.init))
  let pressed = modifiers.filter { wanted.contains($0.name) }
  guard pressed.count == wanted.count else { throw Failure(description: "Unknown modifier in \(names)") }
  var held: CGEventFlags = []
  func send(_ code: CGKeyCode, down: Bool, isModifier: Bool) throws {
    let event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down)
    // Arrow and function keys carry flags of their own, which a real key press keeps.
    let own = isModifier ? [] : (event?.flags ?? []).intersection([.maskNumericPad, .maskSecondaryFn])
    event?.flags = held.union(own)
    try post(event)
    usleep(30_000)
  }
  for modifier in pressed {
    held.insert(modifier.flag)
    try send(modifier.code, down: true, isModifier: true)
  }
  for down in [true, false] { try send(code, down: down, isModifier: false) }
  for modifier in pressed.reversed() {
    held.remove(modifier.flag)
    try send(modifier.code, down: false, isModifier: true)
  }
}

// MARK: - Input sources, pasteboard and default apps

func currentInputSource() -> String {
  let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
  guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
  return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
}

/// Adds the input source to the user's list and selects it, as System Settings and the input menu do.
func selectInputSource(_ identifier: String) throws {
  let filter = [kTISPropertyInputSourceID as String: identifier] as CFDictionary
  let found = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
  guard let source = found.first else { throw Failure(description: "No input source \(identifier)") }
  TISEnableInputSource(source)
  TISSelectInputSource(source)
}

func pasteboardState() -> [String: Any] {
  let board = NSPasteboard.general
  return [
    "changeCount": board.changeCount, "text": board.string(forType: .string) ?? "",
    "types": board.types?.map(\.rawValue) ?? [],
  ]
}

func writePasteboard(text: String, html: String?) {
  NSPasteboard.general.clearContents()
  if let html { NSPasteboard.general.setString(html, forType: .html) }
  NSPasteboard.general.setString(text, forType: .string)
}

func defaultApplication(for address: String) throws -> String {
  guard let url = URL(string: address) else { throw Failure(description: "Not a URL: \(address)") }
  let application = NSWorkspace.shared.urlForApplication(toOpen: url)
  return application.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? ""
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
    ("enabled", kAXEnabledAttribute),
  ] {
    if let flag = attribute(element, name) as? Bool { result[key] = flag }
  }
  if let rect = frame(of: element) { result["frame"] = rectangle(rect) }
  return result
}

/// Depth first. The budget stops a very large page from stalling the run.
func tree(_ element: AXUIElement, depth: Int, budget: inout Int) -> [String: Any] {
  budget -= 1
  var node = describe(element)
  guard depth > 0, budget > 0 else { return node }
  let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
  if !children.isEmpty {
    node["children"] = children.map { child in tree(child, depth: depth - 1, budget: &budget) }
  }
  return node
}

/// The shortcuts that the app's own menus show. `modifiers` is the AX mask: 1 Shift, 2 Option,
/// 4 Control, 8 without Command.
func menuShortcuts(_ pid: pid_t) -> [[String: Any]] {
  var found: [[String: Any]] = []
  func visit(_ element: AXUIElement, _ menu: String) {
    for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
      let title = attribute(child, kAXTitleAttribute) as? String ?? ""
      let role = attribute(child, kAXRoleAttribute) as? String
      if role == kAXMenuItemRole as String {
        let key = attribute(child, "AXMenuItemCmdChar") as? String ?? ""
        let glyph = attribute(child, "AXMenuItemCmdGlyph") as? Int ?? 0
        if !key.isEmpty || glyph != 0 {
          found.append([
            "menu": menu, "title": title, "key": key, "glyph": glyph,
            "modifiers": attribute(child, "AXMenuItemCmdModifiers") as? Int ?? 0,
            "enabled": attribute(child, kAXEnabledAttribute) as? Bool ?? false,
          ])
        }
      }
      visit(child, role == kAXMenuBarItemRole as String ? title : menu)
    }
  }
  if let bar = attribute(AXUIElementCreateApplication(pid), kAXMenuBarAttribute) {
    visit(bar as! AXUIElement, "")
  }
  return found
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
  case ("key", 3):
    try pressKey(CGKeyCode(number(arguments[1])), flags: modifierFlags(arguments[2]))
  case ("chord", 3): try pressChord(CGKeyCode(number(arguments[1])), arguments[2])
  case ("type", 2): try type(arguments[1])
  case ("input-source", 1): try printJSON(["current": currentInputSource()])
  case ("input-source", 2):
    try selectInputSource(arguments[1])
    usleep(300_000)
    try printJSON(["current": currentInputSource()])
  case ("pasteboard", 1): try printJSON(pasteboardState())
  case ("pasteboard", 2...3):
    writePasteboard(text: arguments[1], html: arguments.count == 3 ? arguments[2] : nil)
    try printJSON(pasteboardState())
  case ("default-app", 2): try printJSON(["bundle": defaultApplication(for: arguments[1])])
  case ("menu-shortcuts", 2): try printJSON(menuShortcuts(try process(arguments[1])))
  case ("tree", 3):
    var budget = 6000
    let application = AXUIElementCreateApplication(try process(arguments[1]))
    AXUIElementSetMessagingTimeout(application, 5)
    try printJSON(tree(application, depth: Int(number(arguments[2])), budget: &budget))
  case ("pixels", 4...) where arguments.count.isMultiple(of: 2):
    let values = try arguments.dropFirst(2).map(number)
    let points = stride(from: 0, to: values.count, by: 2).map {
      CGPoint(x: values[$0], y: values[$0 + 1])
    }
    try printJSON(pixels(in: arguments[1], at: points))
  case ("activate", 2):
    let application = NSRunningApplication(processIdentifier: try process(arguments[1]))
    try printJSON(["activated": application?.activate() ?? false])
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
