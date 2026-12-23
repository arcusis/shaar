// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// A sheet starts with the direction of its own window, not with that of the app's language.
@MainActor
final class SheetDirectionTests: XCTestCase {
  private let language = BrowserLanguage.currentLaunchLanguage

  func testSheetsLookTheSameInAWindowOfEitherDirection() throws {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.test/harbour/")!))
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: ARCChromiumRuntime()), store: store)
    store.engine = engine
    let profileID = store.session.selectedSpace.profileID
    addDownload(to: engine, profileID: profileID)
    let page = try XCTUnwrap(store.session.selectedSpace.selectedTab)
    let sheets: [(name: String, sheet: BrowserSheet)] = [
      ("permission", .websitePermission(try permission(page, profileID: profileID))),
      ("downloads", .downloads(profileID: profileID)),
      ("library", .library(profileID: profileID, section: .bookmarks)),
      ("share", .webShare(try share(page, profileID: profileID))),
      ("leave-page", .javascriptDialog(try leaveQuestion(page, profileID: profileID))),
    ]
    for (name, sheet) in sheets {
      let view = BrowserWindowSheets(store: store).presented(sheet)
      let expected = try draw(
        view, in: language.isRightToLeft ? .rightToLeft : .leftToRight, name: "sheet-\(name)")
      let turned = try draw(
        view, in: language.isRightToLeft ? .leftToRight : .rightToLeft, name: "sheet-\(name)")
      XCTAssertEqual(turned, expected, "\(name) took the direction of its window")
    }
  }

  func testDeletingAProfileDraws() throws {
    let profiles = ["Personal", "Work"].map {
      BrowserSettingsProfile(id: UUID(), name: $0, spaces: [])
    }
    let view = ProfileDeletionConfirmation(
      profile: profiles[0], profiles: profiles,
      onDeleteProfile: { _, _ in XCTFail("Drawing must not delete a profile") }, onDismiss: {}
    )
    .settingsLocalization()
    XCTAssertFalse(try draw(view, in: .leftToRight, name: "sheet-delete-profile").isEmpty)
  }

  /// Without an alignment of its own a text field follows the app, which has one direction only.
  func testTextFieldsBeginWhereTheLanguageBegins() throws {
    let host = NSHostingView(rootView: TextField("", text: .constant("")).shellLocalization())
    host.frame.size = NSSize(width: 200, height: 30)
    host.layoutSubtreeIfNeeded()
    let field = try XCTUnwrap(textField(in: host))
    XCTAssertEqual(field.alignment, language.isRightToLeft ? .right : .left)
  }

  private func textField(in view: NSView) -> NSTextField? {
    view as? NSTextField ?? view.subviews.lazy.compactMap { self.textField(in: $0) }.first
  }

  private func draw(_ view: some View, in direction: LayoutDirection, name: String) throws -> Data {
    let root = view.fixedSize()
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, .light)
      .environment(\.layoutDirection, direction)
      .transaction { $0.disablesAnimations = true }
    let output = URL(
      fileURLWithPath: "build/Verification/localization-visuals/\(language.localeIdentifier)",
      isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let url = output.appending(path: "\(name).png")
    let size = NSHostingView(rootView: root).fittingSize
    try VisualCapture.renderOffscreen(root, size: size, appearance: .aqua, to: url)
    return try Data(contentsOf: url)
  }

  private func addDownload(to engine: BrowserEngine, profileID: UUID) {
    engine.downloads.changed(
      [
        "id": UUID().uuidString, "filename": "harbour.pdf", "path": "/tmp/harbour.pdf",
        "url": "https://example.test/harbour.pdf", "state": "downloading", "paused": true,
        "dangerous": false, "offTheRecord": false, "received": 45.0, "total": 100.0,
        "startTime": 1.0,
      ], profileID: profileID)
  }

  private func permission(_ page: BrowserTab, profileID: UUID) throws -> WebsitePermissionRequest {
    try XCTUnwrap(
      WebsitePermissionRequest(
        id: "direction", profileID: profileID, tabID: page.id, pageURL: page.url,
        requestingOrigin: URL(string: "https://example.test/")!, kinds: [.location]))
  }

  private func share(_ page: BrowserTab, profileID: UUID) throws -> WebShareRequest {
    try XCTUnwrap(
      WebShareRequest(payload: [
        "id": UUID().uuidString, "profileID": profileID.uuidString, "tabID": page.id.uuidString,
        "pageURL": page.url.absoluteString, "origin": "https://example.test",
        "frameID": "direction", "userActivated": true, "title": "Harbour", "text": "Read this",
        "url": page.url.absoluteString,
      ]))
  }

  private func leaveQuestion(_ page: BrowserTab, profileID: UUID) throws -> JavaScriptDialogRequest
  {
    try XCTUnwrap(
      JavaScriptDialogRequest(payload: [
        "id": "direction", "profileID": profileID.uuidString, "tabID": page.id.uuidString,
        "pageURL": page.url.absoluteString, "origin": "https://example.test",
        "dialogType": "beforeUnload", "message": "", "defaultPrompt": "",
      ]))
  }
}
