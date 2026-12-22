// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import SwiftUI

/// Opens the fullscreen window for the page of one browser or Mini window, and tells that
/// window's engine what happens to it (#4094).
@MainActor
final class FullscreenPageWindows {
  /// The page's window got the keyboard, so its browser window counts as the focused one.
  var onKey: (() -> Void)?
  private weak var store: BrowserStore?
  private weak var engine: BrowserEngine?
  private var presence: WindowPresenceObservers?
  private var observers: [NSObjectProtocol] = []
  var isObserving: Bool { presence != nil }

  init(store: BrowserStore, engine: BrowserEngine) {
    self.store = store
    self.engine = engine
  }

  isolated deinit {
    stop()
  }

  /// The hidden setting is on and the engine can show a page outside of its browser window.
  static func areEnabled(for runtime: ARCChromiumRuntime) -> Bool {
    UserDefaults.standard.bool(forKey: HTMLFullscreenWindowController.settingKey)
      && (runtime as? ARCShaarRuntime)?.supportsSeparatePageWindow() == true
  }

  var host: HTMLFullscreenWindowController.Host {
    .init(
      page: { [weak self] in
        guard let self, let tab = store?.htmlFullscreenTabID,
          let view = engine?.runtime.view(forTabID: tab.uuidString)
        else { return nil }
        return (view, tab)
      },
      openWindow: { [weak self] in self?.open() },
      hint: { [weak store] in
        store.map { NSHostingView(rootView: PageWindowFullscreenHint(store: $0)) }
      },
      focusPage: { [weak engine] in engine?.focusPage($0) },
      wouldFloat: { [weak engine] in engine?.wouldFloat($0) ?? false })
  }

  func stop() {
    presence?.stop()
    presence = nil
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers.removeAll()
  }

  /// An engine window without tabs, so it has no browser and nothing to save or restore.
  private func open() -> HTMLFullscreenWindowController.PageWindow? {
    guard let engine else { return nil }
    let runtime = engine.runtime
    let id = "fullscreen-\(UUID().uuidString)"
    do { try runtime.createWindowID(id) } catch { return nil }
    guard let window = runtime.window(forID: id), let content = runtime.hostView(forWindowID: id)
    else {
      _ = runtime.closeWindowID(id)
      return nil
    }
    observe(window, for: engine)
    return .init(window: window, content: content) { [weak window] in
      // The engine refuses while it is quitting, and then closes the window itself.
      if !runtime.closeWindowID(id) { window?.orderOut(nil) }
    }
  }

  private func observe(_ window: NSWindow, for engine: BrowserEngine) {
    stop()
    presence = WindowPresenceObservers(window: window, engine: engine)
    let center = NotificationCenter.default
    observers = [
      center.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.onKey?() }
      },
      center.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.stop() }
      },
    ]
  }
}
