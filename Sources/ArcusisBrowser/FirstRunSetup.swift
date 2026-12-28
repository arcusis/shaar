// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import os

enum FirstRunLocation: Equatable {
  case installed, diskImage, downloads

  init(application: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
    let path = application.standardizedFileURL.path
    if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") {
      self = .diskImage
    } else if path.hasPrefix(home.appending(path: "Downloads").path + "/") {
      self = .downloads
    } else {
      self = .installed
    }
  }

  var needsInstallation: Bool { self != .installed }
}

enum FirstRunState {
  static func pendingMarker(in directory: URL) throws -> URL? {
    let marker = directory.appending(path: "first-run-pending")
    let workspace = directory.appending(path: "workspace.json")
    let legacySession = directory.appending(path: "session.json")
    // A damaged workspace file is moved aside, and until the next save only its backup is there.
    let known = [workspace, workspace.appendingPathExtension("backup"), legacySession, marker]
    if !known.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data().write(to: marker, options: .atomic)
    }
    return FileManager.default.fileExists(atPath: marker.path) ? marker : nil
  }

  static func complete(_ marker: URL) throws {
    try FileManager.default.removeItem(at: marker)
  }
}

enum FirstRunBrand {
  static var name: String { name(language: .currentLaunchLanguage) }

  static func name(language: BrowserLanguage) -> String {
    language == .hebrew ? "שער" : ProductIdentity.name
  }
}

/// Setup can open behind another app. The click that activates it also presses the button.
private final class FirstRunHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Setup in a window of its own, before the browser windows. Whichever way the user closes it, it is
/// done: the choices are kept and it does not come back.
@MainActor
final class FirstRunSetupWindow: NSObject, NSWindowDelegate {
  let window: NSWindow
  let model: FirstRunSetupModel
  var onClose: (() -> Void)?
  private let marker: URL

  init(model: FirstRunSetupModel, marker: URL) {
    self.model = model
    self.marker = marker
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: FirstRunSetupView.size),
      styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init()
    NativeWindowPlacement.configure(window, as: .auxiliary)
    window.title = SettingsL10n.format("Welcome to %@", .string(FirstRunBrand.name))
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.contentView = FirstRunHostingView(
      rootView: FirstRunSetupView(model: model).settingsLocalization())
    window.delegate = self
    model.onFinish = { [weak self] in self?.window.close() }
  }

  func show() {
    window.center()
    window.makeKeyAndOrderFront(nil)
  }

  /// The user quits Shaar, not the setup, so it comes again at the next start.
  func endWithApp() {
    onClose = nil
    window.delegate = nil
    window.close()
  }

  func windowWillClose(_ notification: Notification) {
    model.saveIdentity()
    // From the disk image it goes on once Shaar is in the Applications folder.
    if !model.location.needsInstallation { completeFirstRun() }
    onClose?()
  }

  private func completeFirstRun() {
    do { try FirstRunState.complete(marker) } catch {
      let message = error.localizedDescription
      Logger(subsystem: "com.arcusis.browser", category: "setup").error(
        "Setup comes again at the next start: \(message, privacy: .private)")
    }
  }
}
