// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A window with nothing but a WebKit page, without any code of Shaar. What does not play here cannot
// play in Shaar on this Mac either. It presses the page's Play button by itself, until it is ended.
// With a number of seconds after the address, the window leaves the screen that long after the press.
// With the word fullscreen it presses the page's button for it instead, and leaves as with Escape.

import AppKit
import WebKit

@MainActor final class Control: NSObject, NSApplicationDelegate, WKNavigationDelegate {
  private let address: URL
  private let hidesAfter: Double?
  private let goesFullscreen: Bool
  private var window: NSWindow?

  init(address: URL, option: String?) {
    self.address = address
    hidesAfter = option.flatMap(Double.init)
    goesFullscreen = option == "fullscreen"
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let configuration = WKWebViewConfiguration()
    configuration.preferences.isElementFullscreenEnabled = true
    let view = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    view.navigationDelegate = self
    let window = NSWindow(
      contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "Plain WebKit"
    window.contentView = view
    window.center()
    // macOS may leave a new app behind the one in use, and then the picture shows the wrong window.
    window.level = .floating
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    self.window = window
    view.load(URLRequest(url: address))
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    if goesFullscreen {
      Task { await visitFullscreen(webView) }
      return
    }
    webView.evaluateJavaScript("document.getElementById('play').click()")
    guard let hidesAfter else { return }
    Task {
      try? await Task.sleep(for: .seconds(hidesAfter))
      window?.orderOut(nil)
    }
  }

  private func visitFullscreen(_ view: WKWebView) async {
    try? await Task.sleep(for: .seconds(1))
    _ = try? await view.evaluateJavaScript("document.getElementById('toggle').click(); 0")
    try? await Task.sleep(for: .seconds(3))
    if view.fullscreenState == .inFullscreen { view.window?.cancelOperation(nil) }
  }
}

guard let address = CommandLine.arguments.dropFirst().first.flatMap(URL.init(string:)) else {
  exit(2)
}
let control = Control(
  address: address, option: CommandLine.arguments.dropFirst(2).first)
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.delegate = control
NSApplication.shared.run()
