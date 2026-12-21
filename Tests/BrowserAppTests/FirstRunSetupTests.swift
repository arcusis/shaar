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

@Test func legacySessionDoesNotStartFirstRun() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  try Data("saved".utf8).write(to: directory.appending(path: "session.json"))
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

/// A window that is never shown gets no SwiftUI clicks. Looking up a context menu uses the same
/// hit test.
@Test @MainActor func hitMarginAcceptsNearMissesWithoutChangingLayout() throws {
  let label = Color.clear.frame(width: 60, height: 20)
  #expect(NSHostingView(rootView: label.hitMargin(8)).fittingSize == NSSize(width: 60, height: 20))

  let size = NSSize(width: 200, height: 100)
  let window = NSWindow(
    contentRect: NSRect(origin: .zero, size: size), styleMask: [], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  let host = NSHostingView(
    rootView: Button(action: {}, label: { label.hitMargin(8) })
      .buttonStyle(.plain)
      .contextMenu { Button("Item") {} }
      .frame(width: size.width, height: size.height))
  window.contentView = host
  host.layoutSubtreeIfNeeded()

  func hits(x: CGFloat) throws -> Bool {
    let event = try #require(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: NSPoint(x: x, y: 50), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
    )
    return host.menu(for: event) != nil
  }
  // The label spans 70 to 130.
  #expect(try hits(x: 100))
  #expect(try hits(x: 64))
  #expect(try !hits(x: 60))
}
