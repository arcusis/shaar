// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct FirstRunSetupTests {
  // MARK: - When setup comes

  @Test func theMarkerStaysUntilSetupIsDone() throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }

    let marker = try #require(try FirstRunState.pendingMarker(in: folder.url))
    #expect(FileManager.default.fileExists(atPath: marker.path))
    try folder.write("saved", to: "workspace.json")
    #expect(try FirstRunState.pendingMarker(in: folder.url) == marker)

    try FirstRunState.complete(marker)
    #expect(try FirstRunState.pendingMarker(in: folder.url) == nil)
  }

  @Test(arguments: ["workspace.json", "session.json", "workspace.json.backup"])
  func someoneWhoUsedShaarBeforeSeesNoSetup(name: String) throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    try folder.write("saved", to: name)
    #expect(try FirstRunState.pendingMarker(in: folder.url) == nil)
  }

  @Test func temporaryPlacesAreRecognized() {
    let home = URL(filePath: "/Users/example", directoryHint: .isDirectory)
    let location = { FirstRunLocation(application: URL(filePath: $0), home: home) }
    #expect(location("/Volumes/Shaar/Shaar.app") == .diskImage)
    #expect(
      location("/private/var/folders/abc/AppTranslocation/xyz/d/Shaar.app") == .diskImage)
    #expect(location("/Users/example/Downloads/Shaar.app") == .downloads)
    #expect(location("/Applications/Shaar.app") == .installed)
  }

  @Test func theNameIsWrittenInTheLanguageOfTheApp() {
    #expect(FirstRunBrand.name(language: .hebrew) == "שער")
    #expect(FirstRunBrand.name(language: .english) == ProductIdentity.name)
  }

  // MARK: - The steps

  @Test func fourStepsLeadToTheBrowser() throws {
    var finished = 0
    let model = try setup()
    model.onFinish = { finished += 1 }
    #expect(model.steps == [.welcome, .importData, .profile, .power])
    for (number, step) in model.steps.enumerated() {
      #expect(model.step == step && model.stepNumber == number + 1)
      #expect(model.isLastStep == (step == .power))
      model.advance()
    }
    #expect(finished == 1 && model.step == .power)
    for step in [FirstRunStep.profile, .importData, .welcome, .welcome] {
      model.goBack()
      #expect(model.step == step)
    }
  }

  @Test func withoutAnImportThereIsNoEmptyStep() {
    let model = FirstRunSetupModel(store: BrowserStore(), location: .installed)
    #expect(model.steps == [.welcome, .profile, .power])
    model.advance()
    #expect(model.step == .profile && model.stepNumber == 2)
  }

  // MARK: - The first profile

  @Test func theProfileAndItsSpaceGetTheSameLook() throws {
    let fixture = try SavedBrowser()
    let model = fixture.setup(step: .profile)
    #expect(model.identity.name == fixture.profile.name)
    model.identity.name = "  Harbour "
    model.identity.symbol = "sailboat"
    model.identity.color = ProfileColorChoice(tint: .forest)
    model.advance()

    #expect(fixture.profile.name == "Harbour" && fixture.profile.symbol == "sailboat")
    #expect(fixture.profile.tint == .forest)
    #expect(fixture.space.name == "Harbour" && fixture.space.symbol == "sailboat")
    #expect(fixture.space.tint == .forest)
  }

  /// An empty name used to throw the color away too.
  @Test func withoutANameTheColorAndTheIconStillCount() throws {
    let fixture = try SavedBrowser()
    let (profile, space) = (fixture.profile.name, fixture.space.name)
    let model = fixture.setup(step: .profile)
    model.identity.name = "   "
    model.identity.symbol = "leaf"
    model.identity.color = ProfileColorChoice(tint: .rose)
    model.goBack()

    #expect(fixture.profile.name == profile && fixture.space.name == space)
    #expect(fixture.profile.tint == .rose && fixture.space.tint == .rose)
    #expect(fixture.profile.symbol == "leaf" && fixture.space.symbol == "leaf")
    #expect(model.identity.name == profile)
  }

  @Test func whoChangesNothingKeepsTheProfileAsItIs() throws {
    let fixture = try SavedBrowser()
    let before = fixture.workspace.workspace
    let model = fixture.setup()
    for _ in model.steps { model.advance() }
    #expect(fixture.workspace.workspace.catalog == before.catalog)
  }

  /// After an import the window shows another Space, but the first profile is still the first.
  @Test func theFirstProfileStaysTheSubjectAfterAnImport() throws {
    let fixture = try SavedBrowser()
    let first = fixture.space.id
    let model = fixture.setup(step: .importData)
    let other = try #require(fixture.store.session.spaces.last { $0.id != first })
    fixture.store.perform(.space(other.id))
    model.advance()
    model.identity.name = "Harbour"
    model.advance()
    #expect(fixture.store.session.spaces.first { $0.id == first }?.name == "Harbour")
    #expect(fixture.store.session.selectedSpace.name == other.name)
  }

  // MARK: - Default browser

  @Test func theDefaultBrowserIsSetOrTheFailureIsSaid() async {
    var isDefault = false
    var works = false
    let model = FirstRunSetupModel(
      store: BrowserStore(), location: .installed,
      makeDefaultBrowser: {
        guard works else { throw CocoaError(.userCancelled) }
        isDefault = true
      }, checkDefaultBrowser: { isDefault })
    await model.becomeDefaultBrowser()
    #expect(!model.isDefaultBrowser)
    #expect(model.defaultBrowserFailure == FirstRunSetupModel.defaultBrowserFailure())
    works = true
    await model.becomeDefaultBrowser()
    #expect(model.isDefaultBrowser && model.defaultBrowserFailure == nil)
  }

  // MARK: - The window

  @Test func closingTheWindowEndsSetupAndKeepsTheChoices() throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    let fixture = try SavedBrowser()
    let marker = try #require(try FirstRunState.pendingMarker(in: folder.url))
    let setup = FirstRunSetupWindow(model: fixture.setup(step: .profile), marker: marker)
    var closed = 0
    setup.onClose = { closed += 1 }
    setup.model.identity.name = "Harbour"
    setup.window.performClose(nil)

    #expect(closed == 1 && !FileManager.default.fileExists(atPath: marker.path))
    #expect(fixture.profile.name == "Harbour")
  }

  @Test func skippingEndsSetupFromEveryStep() throws {
    for step in FirstRunStep.allCases {
      let folder = try TemporaryFolder()
      defer { folder.remove() }
      let marker = try #require(try FirstRunState.pendingMarker(in: folder.url))
      let setup = FirstRunSetupWindow(model: try setup(step: step), marker: marker)
      setup.model.finish()
      #expect(!FileManager.default.fileExists(atPath: marker.path), "\(step)")
    }
  }

  /// From the disk image it goes on once Shaar is in the Applications folder.
  @Test(arguments: [FirstRunLocation.diskImage, .downloads])
  func outsideOfApplicationsSetupComesAgain(_ location: FirstRunLocation) throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    let marker = try #require(try FirstRunState.pendingMarker(in: folder.url))
    let setup = FirstRunSetupWindow(model: try setup(location: location), marker: marker)
    var closed = 0
    setup.onClose = { closed += 1 }
    setup.model.finish()
    #expect(closed == 1 && FileManager.default.fileExists(atPath: marker.path))
  }

  @Test func quittingIsNotTheEndOfSetup() throws {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    let marker = try #require(try FirstRunState.pendingMarker(in: folder.url))
    let setup = FirstRunSetupWindow(model: try setup(), marker: marker)
    setup.onClose = { Issue.record("The browser windows must not come when Shaar quits") }
    setup.endWithApp()
    #expect(FileManager.default.fileExists(atPath: marker.path))
  }

  /// A marker that cannot be deleted must not hold the user in setup.
  @Test func theWindowClosesEvenIfTheMarkerStays() throws {
    let setup = FirstRunSetupWindow(
      model: try setup(), marker: URL(filePath: "/nowhere/\(UUID().uuidString)"))
    var closed = 0
    setup.onClose = { closed += 1 }
    setup.model.finish()
    #expect(closed == 1)
  }

  // MARK: - Clicks

  @Test func theClickThatActivatesTheWindowAlsoPressesTheButton() throws {
    let setup = FirstRunSetupWindow(
      model: try setup(), marker: URL(filePath: "/nowhere/\(UUID().uuidString)"))
    defer { setup.endWithApp() }
    let content = try #require(setup.window.contentView)
    content.layoutSubtreeIfNeeded()
    let frameView = try #require(content.superview)
    let target = try #require(content.hitTest(frameView.convert(Self.skipSetup, from: nil)))
    #expect(target.acceptsFirstMouse(for: nil))
    #expect(!setup.window.isVisible)
  }

  @Test func theButtonsOfTheFirstStepDoWhatTheySay() throws {
    var finished = 0
    let model = try setup()
    model.onFinish = { finished += 1 }
    let clicks = OffscreenClicks(FirstRunSetupView(model: model), size: FirstRunSetupView.size)
    defer { clicks.close() }
    clicks.click(at: Self.skipSetup)
    #expect(finished == 1 && model.step == .welcome)
    clicks.click(at: Self.getStarted)
    #expect(finished == 1 && model.step == .importData)
  }

  /// Points in the window, from its lower left corner. The app is left to right in these tests.
  private static let skipSetup = NSPoint(x: 62, y: 31)
  private static let getStarted = NSPoint(x: 648, y: 31)

  private func setup(
    step: FirstRunStep = .welcome, location: FirstRunLocation = .installed
  ) throws -> FirstRunSetupModel {
    FirstRunSetupModel(
      store: BrowserStore(), location: location, browserImport: try BrowserImportExample.model(),
      step: step)
  }
}

/// A new browser with the store of its only window.
@MainActor
private struct SavedBrowser {
  let workspace: BrowserWorkspaceStore
  let store: BrowserStore
  private let profileID: UUID
  private let spaceID: UUID

  init() throws {
    workspace = try BrowserWorkspaceStore(initialSession: .fresh())
    store = try #require(workspace.stores.values.first)
    spaceID = store.session.selectedSpace.id
    profileID = store.session.selectedSpace.profileID
  }

  var profile: BrowserProfile {
    workspace.workspace.catalog.profiles.first { $0.id == profileID }!
  }
  var space: BrowserSpace { workspace.workspace.catalog.spaces.first { $0.id == spaceID }! }

  func setup(step: FirstRunStep = .welcome) -> FirstRunSetupModel {
    FirstRunSetupModel(
      store: store, workspace: workspace, location: .installed,
      browserImport: try? BrowserImportExample.model(), step: step)
  }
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

  func click(at point: NSPoint) {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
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
