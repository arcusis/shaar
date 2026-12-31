// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Quartz
import SwiftUI
import Testing
import WebKit

@testable import ArcusisBrowser

@Suite @MainActor
struct QuickLookScrollbarLayoutTests {
  @Test func expandedLayoutHelperOnlyExpandsHorizontallyCenteredFrames() {
    let centered = QuickLookEdgeScrollbarController.expandedLayoutIfHorizontallyCentered(
      webViewFrame: NSRect(x: 187, y: 0, width: 625, height: 700),
      superviewWidth: 1000)
    #expect(centered?.frame == NSRect(x: 0, y: 0, width: 1000, height: 700))
    #expect(centered?.originalPageWidth == 625)

    // Full-width and zero-width containers are left untouched.
    #expect(
      QuickLookEdgeScrollbarController.expandedLayoutIfHorizontallyCentered(
        webViewFrame: NSRect(x: 0, y: 0, width: 1000, height: 700),
        superviewWidth: 1000) == nil)
    #expect(
      QuickLookEdgeScrollbarController.expandedLayoutIfHorizontallyCentered(
        webViewFrame: NSRect(x: 10, y: 0, width: 200, height: 700),
        superviewWidth: 0) == nil)

    let script = QuickLookEdgeScrollbarController.centeringScript(pageWidth: 625.4)
    #expect(script.contains("max-width: 625px"))
    #expect(script.contains("margin-left: auto !important"))
    #expect(script.contains("margin-right: auto !important"))
    #expect(script.contains("background-color: #ececec"))
    #expect(script.contains("background-color: #262626"))
    #expect(script.contains("background-color: #ffffff"))
  }

  @Test func docxQuickLookExpandsCenteredWebViewToWindowEdgeAcrossResizes() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("shaar-ql-scrollbar-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let txtURL = dir.appendingPathComponent("sample.txt")
    let docxURL = dir.appendingPathComponent("sample.docx")
    let paragraphs = (1...120).map { "Paragraph \($0): Quick Look scrollbar edge check." }
      .joined(separator: "\n\n")
    try paragraphs.write(to: txtURL, atomically: true, encoding: .utf8)

    let convert = Process()
    convert.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
    convert.arguments = ["-convert", "docx", "-output", docxURL.path, txtURL.path]
    try convert.run()
    convert.waitUntilExit()
    #expect(convert.terminationStatus == 0)

    let page = UnseenPage(
      FileViewerQuickLookView(url: docxURL),
      size: NSSize(width: 1000, height: 700))
    defer { page.close() }

    let deadline = Date().addingTimeInterval(4.0)
    var webView: WKWebView?
    while webView == nil && Date() < deadline {
      page.settle()
      webView = QuickLookEdgeScrollbarController.findEmbeddedWebView(in: page.host)
      if webView == nil {
        try await Task.sleep(for: .milliseconds(50))
      }
    }
    let wv = try #require(webView)
    let superview = try #require(wv.superview)

    try await Task.sleep(for: .milliseconds(150))
    page.settle()

    #expect(superview.bounds.width >= 999)
    #expect(wv.frame.minX == 0)
    #expect(abs(wv.frame.maxX - superview.bounds.width) < 1)

    // Widening, narrowing below page width, and widening again keep the scrollbar flush.
    for targetWidth in [1200.0, 500.0, 1100.0] {
      let size = NSSize(width: targetWidth, height: 700)
      page.host.window?.setContentSize(size)
      page.host.frame = NSRect(origin: .zero, size: size)
      page.host.layoutSubtreeIfNeeded()
      page.settle()
      #expect(wv.frame.minX == 0)
      #expect(abs(wv.frame.maxX - superview.bounds.width) < 1)
    }
  }
}
