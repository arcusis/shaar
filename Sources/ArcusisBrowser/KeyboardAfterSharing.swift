// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ScreenCaptureKit

/// Gives the keyboard back to the window that asked to share, once the picker of macOS ends.
/// After the choice of a window, Control Center is in front although it shows nothing, and
/// without this the next click in the page only wakes Shaar.
@MainActor
final class KeyboardAfterSharing {
  static let shared = KeyboardAfterSharing()

  /// What this needs from the app. Tests replace it.
  struct App {
    /// macOS can name another program as the front one while the app still counts as active.
    var isActive: @MainActor () -> Bool = {
      NSApp.isActive && NSWorkspace.shared.frontmostApplication == .current
    }
    var keyWindow: @MainActor () -> NSWindow? = { NSApp.keyWindow }
    var comeForward: @MainActor () -> Void = {
      KeyboardAfterSharing.comeForward(from: NSWorkspace.shared.frontmostApplication)
    }
    var watchPicker: @MainActor (any SCContentSharingPickerObserver) -> Void = {
      SCContentSharingPicker.shared.add($0)
    }
    var leavePicker: @MainActor (any SCContentSharingPickerObserver) -> Void = {
      SCContentSharingPicker.shared.remove($0)
    }
    /// Tells which program comes to the front.
    var programs = NSWorkspace.shared.notificationCenter
  }

  private weak var window: NSWindow?
  private let app: App
  private var observer: PickerObserver?
  private var activations: NSObjectProtocol?
  private var returning: Task<Void, Never>?

  init(app: App = App()) { self.app = app }

  /// Called right before the picker of macOS opens for a page in this window.
  func pickerOpens(for window: NSWindow?) {
    forget()
    guard let window, app.isActive() else { return }
    self.window = window
    let observer = PickerObserver { [weak self] in self?.pickerEnded() }
    app.watchPicker(observer)
    self.observer = observer
    activations = app.programs.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      let key = NSWorkspace.applicationUserInfoKey
      let other = note.userInfo?[key] as? NSRunningApplication
      let isOrdinary = other?.activationPolicy == .regular && other != .current
      MainActor.assumeIsolated { self?.anotherProgramCameForward(isOrdinary: isOrdinary) }
    }
  }

  /// The user went to an ordinary app. The picker belongs to a part of macOS that is none, and it
  /// may come forward again after that.
  func anotherProgramCameForward(isOrdinary: Bool) {
    if isOrdinary { forget() }
  }

  func pickerEnded() {
    guard window != nil, returning == nil else { return }
    returning = Task { [weak self] in await self?.giveKeyboardBack() }
  }

  /// macOS ignores a plain `activate()` here. It agrees if the request names the program in front.
  static func comeForward(
    from front: NSRunningApplication?, as own: NSRunningApplication = .current
  ) {
    guard let front, front != own, front.activationPolicy != .regular else { return }
    own.activate(from: front, options: [])
  }

  /// Control Center may come to the front a moment after the picker said that it ended.
  private func giveKeyboardBack() async {
    takeKeyboard()
    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
    takeKeyboard()
    forget()
  }

  private func takeKeyboard() {
    guard let window, window.isVisible, !hasKeyboard(window), !userChoseAnotherWindow else {
      return
    }
    app.comeForward()
    window.makeKeyAndOrderFront(nil)
  }

  private func hasKeyboard(_ window: NSWindow) -> Bool {
    app.isActive() && app.keyWindow() === window
  }

  private var userChoseAnotherWindow: Bool {
    guard app.isActive(), let key = app.keyWindow() else { return false }
    return key !== window
  }

  private func forget() {
    returning?.cancel()
    returning = nil
    window = nil
    if let observer { app.leavePicker(observer) }
    observer = nil
    if let activations { app.programs.removeObserver(activations) }
    activations = nil
  }
}

/// Hears of every way in which the picker of macOS ends. The engine has an observer of its own.
private final class PickerObserver: NSObject, SCContentSharingPickerObserver {
  private let ended: @MainActor () -> Void

  init(ended: @escaping @MainActor () -> Void) { self.ended = ended }

  func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
    tell()
  }

  func contentSharingPicker(
    _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?
  ) {
    tell()
  }

  func contentSharingPickerStartDidFailWithError(_ error: any Error) { tell() }

  private func tell() {
    let ended = ended
    Task { @MainActor in ended() }
  }
}
