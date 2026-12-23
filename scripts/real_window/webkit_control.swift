// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A window with nothing but a WebKit page, without any code of Shaar. What does not play here cannot
// play in Shaar on this Mac either. It presses the page's Play button by itself, until it is ended.
// With a number of seconds after the address, the window leaves the screen that long after the press.

import AppKit
import WebKit

@MainActor final class Control: NSObject, NSApplicationDelegate, WKNavigationDelegate {
  private let address: URL
  private let hidesAfter: Double?
  private var window: NSWindow?

  init(address: URL, hidesAfter: Double?) {
    self.address = address
    self.hidesAfter = hidesAfter
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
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
    webView.evaluateJavaScript("document.getElementById('play').click()")
    guard let hidesAfter else { return }
    Task {
      try? await Task.sleep(for: .seconds(hidesAfter))
      window?.orderOut(nil)
    }
  }
}

guard let address = CommandLine.arguments.dropFirst().first.flatMap(URL.init(string:)) else {
  exit(2)
}
let control = Control(
  address: address, hidesAfter: CommandLine.arguments.dropFirst(2).first.flatMap(Double.init))
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.delegate = control
NSApplication.shared.run()
