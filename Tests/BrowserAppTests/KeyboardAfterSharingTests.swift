// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserTestSupport
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct KeyboardAfterSharingTests {
  /// Never shown. It only counts.
  private final class Window: NSWindow {
    var takes = 0
    var onTake: () -> Void = {}
    override var isVisible: Bool { true }

    init() {
      super.init(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
      isReleasedWhenClosed = false
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
      takes += 1
      onTake()
    }
  }

  /// An app whose keyboard the picker of macOS took.
  @MainActor
  private final class Fixture {
    let window = Window()
    var isActive = true
    var keyWindow: NSWindow?
    /// How often macOS says no before it lets the app come back.
    var refusals = 0
    private(set) var requests = 0

    lazy var keyboard = KeyboardAfterSharing(
      app: .init(
        isActive: { [unowned self] in isActive }, keyWindow: { [unowned self] in keyWindow },
        comeForward: { [unowned self] in comeForward() }, watchesPicker: false))

    init() { window.onTake = { [unowned self] in if isActive { keyWindow = window } } }

    private func comeForward() {
      requests += 1
      if requests > refusals { isActive = true }
    }

    func openPicker() {
      keyboard.pickerOpens(for: window)
      isActive = false
      keyWindow = nil
    }
  }

  @Test func givesTheKeyboardBackWhenThePickerEnds() async {
    let fixture = Fixture()
    fixture.openPicker()
    #expect(fixture.window.takes == 0)
    fixture.keyboard.anotherProgramCameForward(isOrdinary: false)
    fixture.keyboard.pickerEnded()
    #expect(await eventually { fixture.keyWindow === fixture.window })
    #expect(fixture.isActive)
  }

  @Test func looksOnceMoreWhenTheFirstRequestDidNotHelp() async {
    let fixture = Fixture()
    fixture.refusals = 1
    fixture.openPicker()
    fixture.keyboard.pickerEnded()
    #expect(await eventually { fixture.keyWindow === fixture.window })
    #expect(fixture.requests == 2)
  }

  @Test func leavesTheUserInAnotherApp() async throws {
    let fixture = Fixture()
    fixture.openPicker()
    fixture.keyboard.anotherProgramCameForward(isOrdinary: true)
    fixture.keyboard.anotherProgramCameForward(isOrdinary: false)
    fixture.keyboard.pickerEnded()
    try await Task.sleep(for: .milliseconds(300))
    #expect(fixture.requests == 0)
    #expect(fixture.window.takes == 0)
  }

  @Test func staysBehindWhenShaarWasNotActive() async throws {
    let fixture = Fixture()
    fixture.isActive = false
    fixture.openPicker()
    fixture.keyboard.pickerEnded()
    try await Task.sleep(for: .milliseconds(300))
    #expect(fixture.requests == 0)
  }

  @Test func leavesTheKeyboardWithAnotherWindowOfShaar() async throws {
    let fixture = Fixture()
    let other = Window()
    fixture.openPicker()
    fixture.isActive = true
    fixture.keyWindow = other
    fixture.keyboard.pickerEnded()
    try await Task.sleep(for: .milliseconds(300))
    #expect(fixture.keyWindow === other)
    #expect(fixture.window.takes == 0)
  }

  @Test func onlyAWindowOrAScreenOpensThePickerOfMacOS() {
    #expect(DesktopCaptureSource.opensSystemPicker("window"))
    #expect(DesktopCaptureSource.opensSystemPicker("screen"))
    #expect(!DesktopCaptureSource.opensSystemPicker("window:12:0"))
    #expect(!DesktopCaptureSource.opensSystemPicker("tab:\(UUID().uuidString):0"))
  }
}
