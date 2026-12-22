// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreLocation

/// Brings Shaar back after the user answered the macOS question about location (#4025).
///
/// A click on that question makes the system process that shows it the active app. It stays so after
/// the answer, and Shaar's page is left without the keyboard. The answer, Shaar's loss of the active
/// state and the other app's arrival reach Shaar within milliseconds and in no fixed order, so each
/// of them asks whether to return. The return happens once, and never when the user went elsewhere.
@MainActor
final class LocationQuestion: NSObject {
  enum App { case shaar, question, other }

  /// The app the user is in, as far as this question is concerned.
  private enum Place { case shaar, questionFromShaar, elsewhere }

  private let notifications: NotificationCenter
  private let isAppActive: () -> Bool
  private let keyWindow: () -> NSWindow?
  private let returnTo: (NSWindow) -> Void
  private var place = Place.elsewhere
  private var isUndecided = false
  private var isAnswered = false
  private weak var window: NSWindow?
  private var manager: CLLocationManager?
  private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

  /// The browser host makes this before the engine creates the app object, so nothing here may ask
  /// AppKit or CoreLocation.
  init(
    notifications: NotificationCenter = .default,
    isAppActive: @escaping () -> Bool = { NSApp.isActive },
    keyWindow: @escaping () -> NSWindow? = { NSApp.keyWindow },
    returnTo: @escaping (NSWindow) -> Void = {
      NSApp.activate()
      $0.makeKeyAndOrderFront(nil)
    }
  ) {
    self.notifications = notifications
    self.isAppActive = isAppActive
    self.keyWindow = keyWindow
    self.returnTo = returnTo
  }

  isolated deinit { stop() }

  /// Watching asks nothing. macOS asks only when a page wants the location.
  func start() {
    observeShaar()
    observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification) {
      let key = NSWorkspace.applicationUserInfoKey
      guard let app = $1.userInfo?[key] as? NSRunningApplication else { return }
      $0.cameForward(Self.kind(of: app))
    }
    let manager = CLLocationManager()
    manager.delegate = self
    self.manager = manager
  }

  func observeShaar() {
    place = isAppActive() ? .shaar : .elsewhere
    observe(notifications, NSApplication.willResignActiveNotification) { question, _ in
      question.window = question.keyWindow()
    }
    observe(notifications, NSApplication.didResignActiveNotification) { question, _ in
      question.returnIfAnswered()
    }
  }

  func stop() {
    for observer in observers { observer.center.removeObserver(observer.token) }
    observers.removeAll()
    manager?.delegate = nil
    manager = nil
  }

  func cameForward(_ app: App) {
    switch app {
    case .shaar: place = .shaar
    case .question: if place == .shaar { place = .questionFromShaar }
    case .other:
      place = .elsewhere
      isAnswered = false
    }
    returnIfAnswered()
  }

  /// macOS reports a refusal in the same way as a permission, and the current state at the start.
  func statusChanged(_ status: CLAuthorizationStatus) {
    isAnswered = isUndecided && status != .notDetermined && place != .elsewhere
    isUndecided = status == .notDetermined
    returnIfAnswered()
  }

  private func returnIfAnswered() {
    guard isAnswered, place == .questionFromShaar, !isAppActive() else { return }
    isAnswered = false
    guard let window, window.isVisible else { return }
    returnTo(window)
  }

  private static func kind(of app: NSRunningApplication) -> App {
    if app == .current { return .shaar }
    return app.bundleIdentifier == "com.apple.CoreLocationAgent" ? .question : .other
  }

  private func observe(
    _ center: NotificationCenter, _ name: Notification.Name,
    _ action: @escaping @MainActor (LocationQuestion, Notification) -> Void
  ) {
    let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
      nonisolated(unsafe) let note = note
      MainActor.assumeIsolated {
        if let self { action(self, note) }
      }
    }
    observers.append((center, token))
  }
}

extension LocationQuestion: CLLocationManagerDelegate {
  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let status = manager.authorizationStatus
    MainActor.assumeIsolated { statusChanged(status) }
  }
}
