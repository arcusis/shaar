// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// What a Space without a page shows, right after setup and later.
@Suite @MainActor
struct SpaceStartSurfaceTests {
  @Test func onlyANewBrowserOffersTheFirstSteps() throws {
    let store = BrowserStore()
    #expect(store.isNewBrowser)
    let address = try #require(URL(string: "https://a.example/"))
    let opened = store.session.open(address)
    let tab = try #require(opened)
    #expect(!store.isNewBrowser)
    store.closeTab(tab)
    #expect(!store.isNewBrowser, "A closed tab was used too")
  }

  @Test func anImportEndsTheFirstSteps() throws {
    let model = try BrowserImportExample.model()
    let store = try #require(model.actions.workspace.stores.values.first)
    #expect(store.isNewBrowser)
    model.show(BrowserImportExample.arc)
    model.bringOver()
    #expect(!store.isNewBrowser)
  }

  @Test(
    arguments: [LayoutDirection.leftToRight, .rightToLeft], [NSAppearance.Name.aqua, .darkAqua])
  func itIsDrawn(_ direction: LayoutDirection, _ appearance: NSAppearance.Name) throws {
    let store = BrowserStore()
    store.importActions = try BrowserImportExample.model().actions
    let capture = ProcessInfo.processInfo.environment["SHAAR_SETUP_CAPTURE"]
    let folder = capture.map { URL(filePath: $0) } ?? FileManager.default.temporaryDirectory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let look = "\(appearance == .aqua ? "light" : "dark")-\(direction)"
    let file = folder.appending(path: "start-\(look).png")
    defer { if capture == nil { try? FileManager.default.removeItem(at: file) } }
    let size = NSSize(width: 760, height: 520)
    let image = try VisualCapture.renderOffscreen(
      SpaceStartSurface(store: store)
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .textBackgroundColor))
        .environment(\.layoutDirection, direction),
      size: size, appearance: appearance, to: file)
    #expect(image.size == size)
  }
}
