// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserTestSupport
import ScreenCaptureKit
import Synchronization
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

  /// A program that macOS could name as the one in front.
  private final class Program: NSRunningApplication, @unchecked Sendable {
    private let policy: NSApplication.ActivationPolicy
    private let activations = Mutex<[NSRunningApplication]>([])
    var cameForwardFrom: [NSRunningApplication] { activations.withLock { $0 } }
    override var activationPolicy: NSApplication.ActivationPolicy { policy }

    init(_ policy: NSApplication.ActivationPolicy) {
      self.policy = policy
      super.init()
    }

    override func isEqual(_ object: Any?) -> Bool { object as AnyObject? === self }

    override func activate(
      from application: NSRunningApplication, options: NSApplication.ActivationOptions = []
    ) -> Bool {
      activations.withLock { $0.append(application) }
      return true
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
    /// Who hears of the end of the picker.
    private(set) var observers: [any SCContentSharingPickerObserver] = []
    let programs = NotificationCenter()

    lazy var keyboard = KeyboardAfterSharing(
      app: .init(
        isActive: { [unowned self] in isActive }, keyWindow: { [unowned self] in keyWindow },
        comeForward: { [unowned self] in comeForward() },
        watchPicker: { [unowned self] in observers.append($0) },
        leavePicker: { [weak self] gone in self?.observers.removeAll { $0 === gone } },
        programs: programs))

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

    func bringForward(_ program: NSRunningApplication) {
      programs.post(
        name: NSWorkspace.didActivateApplicationNotification, object: nil,
        userInfo: [NSWorkspace.applicationUserInfoKey: program])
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
    #expect(await eventually { fixture.observers.isEmpty })
  }

  @Test func looksOnceMoreWhenTheFirstRequestDidNotHelp() async {
    let fixture = Fixture()
    fixture.refusals = 1
    fixture.openPicker()
    fixture.keyboard.pickerEnded()
    #expect(await eventually { fixture.keyWindow === fixture.window })
    #expect(fixture.requests == 2)
    #expect(await eventually { fixture.observers.isEmpty })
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

  enum End: CaseIterable { case choice, cancel, failure }

  @Test(arguments: End.allCases)
  func hearsEveryEndOfThePickerAndThenStopsListening(_ end: End) async throws {
    let fixture = Fixture()
    fixture.openPicker()
    let observer = try #require(fixture.observers.first)
    let picker = SCContentSharingPicker.shared
    switch end {
    case .choice: observer.contentSharingPicker(picker, didUpdateWith: SCContentFilter(), for: nil)
    case .cancel: observer.contentSharingPicker(picker, didCancelFor: nil)
    case .failure: observer.contentSharingPickerStartDidFailWithError(CancellationError())
    }
    #expect(await eventually { fixture.keyWindow === fixture.window })
    #expect(await eventually { fixture.observers.isEmpty })
  }

  @Test func listensOnceWhenThePickerOpensAgain() {
    let fixture = Fixture()
    fixture.openPicker()
    fixture.isActive = true
    fixture.openPicker()
    #expect(fixture.observers.count == 1)
  }

  @Test func onlyAnOrdinaryProgramInFrontEndsTheWaiting() {
    let fixture = Fixture()
    fixture.openPicker()
    fixture.bringForward(Program(.accessory))
    fixture.bringForward(.current)
    #expect(fixture.observers.count == 1)
    fixture.bringForward(Program(.regular))
    #expect(fixture.observers.isEmpty)
  }

  @Test func comesForwardOnlyFromAProgramThatIsNotOrdinary() {
    let own = Program(.regular)
    let controlCenter = Program(.accessory)
    KeyboardAfterSharing.comeForward(from: nil, as: own)
    KeyboardAfterSharing.comeForward(from: own, as: own)
    KeyboardAfterSharing.comeForward(from: Program(.regular), as: own)
    #expect(own.cameForwardFrom.isEmpty)
    KeyboardAfterSharing.comeForward(from: controlCenter, as: own)
    #expect(own.cameForwardFrom == [controlCenter])
  }

  @Test func onlyAWindowOrAScreenOpensThePickerOfMacOS() {
    #expect(DesktopCaptureSource.opensSystemPicker("window"))
    #expect(DesktopCaptureSource.opensSystemPicker("screen"))
    #expect(!DesktopCaptureSource.opensSystemPicker("window:12:0"))
    #expect(!DesktopCaptureSource.opensSystemPicker("tab:\(UUID().uuidString):0"))
  }
}
