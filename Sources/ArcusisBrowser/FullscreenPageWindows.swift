// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ChromiumBridge
import SwiftUI

/// Opens the fullscreen window for the page of one browser window of any kind, and tells that
/// window's engine what happens to it (#4094).
@MainActor
final class FullscreenPageWindows {
  /// The page's window got the keyboard, so its browser window counts as the focused one.
  var onKey: (() -> Void)?
  private let runtime: ARCChromiumRuntime
  private weak var store: BrowserStore?
  /// Decides about the floating video. A private window has none.
  private weak var engine: BrowserEngine?
  private let view: (UUID) -> NSView?
  private let focusPage: (UUID) -> Void
  private var presence: WindowPresenceObservers?
  private var observers: [NSObjectProtocol] = []
  var isObserving: Bool { !observers.isEmpty }

  init(store: BrowserStore, engine: BrowserEngine) {
    let runtime = engine.runtime
    self.runtime = runtime
    self.store = store
    self.engine = engine
    view = { runtime.view(forTabID: $0.uuidString) }
    focusPage = { [weak engine] in engine?.focusPage($0) }
  }

  init(store: BrowserStore, page: PrivatePageSession) {
    let runtime = page.runtime
    let (window, context) = (page.windowID, page.contextID)
    self.runtime = runtime
    self.store = store
    view = { runtime.view(forPrivateTabID: $0.uuidString, windowID: window, contextID: context) }
    focusPage = { [weak page] in page?.focusPage($0) }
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
        guard let self, let tab = store?.htmlFullscreenTabID, let page = view(tab) else {
          return nil
        }
        return (page, tab)
      },
      openWindow: { [weak self] in self?.open() },
      hint: { [weak store] in
        store.map { NSHostingView(rootView: PageWindowFullscreenHint(store: $0)) }
      },
      focusPage: focusPage,
      wouldFloat: { [weak engine] in engine?.wouldFloat($0) ?? false },
      keyboardLocked: Self.keyboardLocked,
      showEscapeHint: { [weak store] in store?.showsSecondEscapeHint = $0 })
  }

  /// Chromium keeps the live lock on the focused renderer view. Its isKeyLocked: deliberately
  /// excludes Escape, and a site's permission says nothing about whether it holds the lock now.
  /// Leave Escape to Chromium if this engine does not expose the flag.
  private static func keyboardLocked(in window: NSWindow) -> Bool {
    guard let view = window.firstResponder as? NSView,
      let renderer = NSClassFromString("RenderWidgetHostViewCocoa") as? NSView.Type,
      view.isKind(of: renderer),
      renderer.accessInstanceVariablesDirectly,
      let flag = class_getInstanceVariable(renderer, "_keyboardLockActive"),
      let encoding = ivar_getTypeEncoding(flag), String(cString: encoding) == "B"
    else { return false }
    return view.value(forKey: "keyboardLockActive") as? Bool == true
  }

  func stop() {
    presence?.stop()
    presence = nil
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers.removeAll()
  }

  /// An engine window without tabs, so it has no browser and nothing to save or restore.
  private func open() -> HTMLFullscreenWindowController.PageWindow? {
    let runtime = runtime
    let id = "fullscreen-\(UUID().uuidString)"
    do { try runtime.createWindowID(id) } catch { return nil }
    guard let window = runtime.window(forID: id), let content = runtime.hostView(forWindowID: id)
    else {
      _ = runtime.closeWindowID(id)
      return nil
    }
    observe(window)
    return .init(window: window, content: content) { [weak window] in
      // The engine refuses while it is quitting, and then closes the window itself.
      if !runtime.closeWindowID(id) { window?.orderOut(nil) }
    }
  }

  private func observe(_ window: NSWindow) {
    stop()
    presence = engine.map { WindowPresenceObservers(window: window, engine: $0) }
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

extension BrowserStore {
  /// A page can also invoke the DOM API itself. Engine 73 reports this after creating the video
  /// window. Keep that window out of sight until its opener has left the fullscreen Space. Ordering
  /// it out would tell Chromium to close the video, and ordering it back in could steal focus.
  func presentFloatingVideo(
    _ video: NSWindow?, for tab: UUID, attachControls: @escaping () -> Void = {}
  ) {
    let present = { [weak video] in
      if let video, video.isVisible { ARCShowVideoWindowOverFullscreenApps(video) }
      attachControls()
    }
    guard let controller = separateFullscreen, controller.pageWindowTabID == tab else {
      return present()
    }
    guard controller.pageWindow?.isOnActiveSpace == true,
      !controller.isHoldingPageWindowForFloatingVideo(for: tab)
    else {
      controller.cancelPictureInPicture(for: tab)
      present()
      controller.dismissForFloatingVideo(for: tab)
      return
    }
    controller.cancelPictureInPicture(for: tab)
    let alpha = video?.alphaValue
    let ignored = video?.ignoresMouseEvents
    video?.ignoresMouseEvents = true
    video?.alphaValue = 0
    controller.preparePictureInPicture(for: tab, alreadyOpen: true) { [weak video] ready in
      defer {
        if let alpha, let ignored {
          video?.ignoresMouseEvents = ignored
          video?.alphaValue = alpha
        }
      }
      if ready { present() }
    }
  }
}

extension HTMLFullscreenPresenting {
  /// Returns true when `command` has to end the fullscreen of `store`, alone or before it runs.
  func endsFullscreen(
    of store: BrowserStore, for command: BrowserMenuCommand, beforeExit: () -> Void = {},
    thenRun run: @escaping () -> Void
  ) -> Bool {
    guard let controller = self as? HTMLFullscreenWindowController,
      store.isHTMLFullscreen || pageWindow != nil
    else { return false }
    if command == .closeTab || command == .closeWindow {
      store.exitHTMLFullscreen()
      return true
    }
    // The browser window is behind the fullscreen one, so what a command shows there stays unseen.
    guard pageWindow != nil, !BrowserMenuCommand.fullscreenPageCommands.contains(command) else {
      return false
    }
    beforeExit()
    store.exitHTMLFullscreen()
    controller.whenPageIsBack(run)
    return true
  }
}

extension BrowserMenuCommand {
  /// Commands for the page itself. They work while it is in its own fullscreen window.
  static let fullscreenPageCommands: Set<BrowserMenuCommand> = [
    .back, .forward, .reload, .hardReload, .stopLoading, .zoomIn, .zoomOut, .actualSize,
    .fullScreen,
  ]
}
