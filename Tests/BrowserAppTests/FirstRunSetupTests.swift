// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Test func firstRunMarkerResumesUntilSetupCompletes() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }

  let marker = try #require(try FirstRunState.pendingMarker(in: directory))
  #expect(FileManager.default.fileExists(atPath: marker.path))
  try Data("saved".utf8).write(to: directory.appending(path: "workspace.json"))
  #expect(try FirstRunState.pendingMarker(in: directory) == marker)

  try FirstRunState.complete(marker)
  #expect(try FirstRunState.pendingMarker(in: directory) == nil)
}

@Test func existingWorkspaceDoesNotStartFirstRun() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  try Data("saved".utf8).write(to: directory.appending(path: "workspace.json"))
  #expect(try FirstRunState.pendingMarker(in: directory) == nil)
}

@Test(arguments: ["session.json", "workspace.json.backup"])
func anOlderCopyDoesNotStartFirstRun(name: String) throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  try Data("saved".utf8).write(to: directory.appending(path: name))
  #expect(try FirstRunState.pendingMarker(in: directory) == nil)
}

@Test func firstRunRecognizesTemporaryLaunchLocations() {
  let home = URL(filePath: "/Users/example", directoryHint: .isDirectory)
  #expect(
    FirstRunLocation(application: URL(filePath: "/Volumes/Shaar/Shaar.app"), home: home)
      == .diskImage)
  #expect(
    FirstRunLocation(
      application: URL(filePath: "/private/var/folders/abc/AppTranslocation/xyz/d/Shaar.app"),
      home: home) == .diskImage)
  #expect(
    FirstRunLocation(
      application: URL(filePath: "/Users/example/Downloads/Shaar.app"), home: home)
      == .downloads)
  #expect(
    FirstRunLocation(application: URL(filePath: "/Applications/Shaar.app"), home: home)
      == .installed)
}

@Test func firstRunProductNameIsLocalizedInHebrew() {
  #expect(FirstRunBrand.name(language: .hebrew) == "שער")
  #expect(FirstRunBrand.name(language: .english) == ProductIdentity.name)
}

@Test @MainActor func setupButtonsAcceptTheClickThatActivatesTheWindow() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let marker = try #require(try FirstRunState.pendingMarker(in: directory))
  let setup = FirstRunSetupWindow(
    store: BrowserStore.preview(showCommand: false), marker: marker, location: .installed)
  defer { setup.window.close() }
  let content = try #require(setup.window.contentView)
  content.layoutSubtreeIfNeeded()

  let frameView = try #require(content.superview)
  let skipSetup = NSPoint(x: 340, y: 33)
  let target = try #require(content.hitTest(frameView.convert(skipSetup, from: nil)))
  #expect(target.acceptsFirstMouse(for: nil))
  #expect(!setup.window.isVisible)
}

@Test @MainActor func hitMarginButtonTakesNearMissesWithoutChangingLayout() {
  let label = Color.clear.frame(width: 60, height: 20)
  var presses = 0
  let button = HitMarginButton(margin: 8, action: { presses += 1 }, label: { label })
  #expect(NSHostingView(rootView: button).fittingSize == NSSize(width: 60, height: 20))

  let clicks = OffscreenClicks(button, size: NSSize(width: 200, height: 100))
  defer { clicks.close() }
  // The label spans 70 to 130 and 40 to 60.
  let near = [(100, 50), (63, 50), (137, 50), (100, 33), (100, 67)]
  let far = [(60, 50), (140, 50), (100, 30), (100, 70)]
  for (x, y) in near {
    presses = 0
    clicks.click(x: CGFloat(x), y: CGFloat(y))
    #expect(presses == 1, "\(x), \(y)")
  }
  presses = 0
  for (x, y) in far { clicks.click(x: CGFloat(x), y: CGFloat(y)) }
  #expect(presses == 0)
}

@Test @MainActor func aClickBesideSkipSetupClosesSetup() {
  var finished = 0
  let setup = FirstRunSetupView(
    store: BrowserStore.preview(showCommand: false), location: .installed,
    onFinish: { finished += 1 })
  let clicks = OffscreenClicks(setup, size: NSSize(width: 760, height: 500))
  defer { clicks.close() }
  let textStart: CGFloat = 313
  for distance in [3, 5, 7] as [CGFloat] {
    finished = 0
    clicks.click(x: textStart - distance, y: 33)
    #expect(finished == 1, "\(distance) points")
  }
  finished = 0
  clicks.click(x: textStart - 12, y: 33)
  #expect(finished == 0)
}

@Test(arguments: [1, 2, 3, 4] as [CGFloat])
@MainActor func aClickBesideAColorSelectsIt(distance: CGFloat) throws {
  let store = BrowserStore.preview(showCommand: false)
  let index = try #require(SpaceTint.allCases.firstIndex(of: .rose))
  try #require(store.session.selectedSpace.tint != .rose)
  let setup = FirstRunSetupView(
    store: store, location: .installed, initialStep: .space, onFinish: {})
  let clicks = OffscreenClicks(setup, size: NSSize(width: 760, height: 500))
  defer { clicks.close() }
  let circleStart = CGFloat(323 + 40 * index)
  clicks.click(x: circleStart - distance, y: 212)
  // Continue saves the selected color.
  clicks.click(x: 690, y: 33)
  #expect(store.session.selectedSpace.tint == .rose)
}

/// Sends mouse events to a SwiftUI view, as the window of a running app does. SwiftUI ignores them
/// in a window that was never ordered in, so this one is, fully transparent and far off every screen.
@MainActor
private struct OffscreenClicks {
  private let window: NSWindow

  init(_ view: some View, size: NSSize) {
    window = NSWindow(
      contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.contentView = NSHostingView(
      rootView: view.frame(width: size.width, height: size.height))
    window.orderFrontRegardless()
    settle()
  }

  func click(x: CGFloat, y: CGFloat) {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
      else { continue }
      window.sendEvent(event)
    }
    settle()
  }

  func close() { window.close() }

  private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
}
