// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Security
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// Everything in the site controls can be reached, also on a low screen. The windows are never put
/// on a screen. `SHAAR_SITE_CONTROLS_CAPTURE` names a folder for pictures. For Hebrew,
/// `BrowserLanguage.selection` is `he`.
@MainActor final class SiteControlsScrollTests: XCTestCase {
  private static let lowRoom: CGFloat = 420
  /// A website has eight permissions and a certificate, a file has neither.
  private static let website = "https://mail.example/inbox"
  private static let file = "file:///tmp/page.html"
  private static let lastEntry = "site-inspect-element"
  /// The model does not keep it alive.
  private let backend = Backend()

  func testThePanelIsAsHighAsItsContents() async throws {
    for (address, name) in [(Self.website, "website"), (Self.file, "file")] {
      let model = await model(address)
      let page = try open(model, maxHeight: 2000, name)
      defer { page.close() }
      let last = try XCTUnwrap(page.element(Self.lastEntry))
      XCTAssertGreaterThanOrEqual(last.frame.minY, 0)
      XCTAssertLessThan(last.frame.minY, 20, "There is empty space below the last entry")
      XCTAssertEqual(page.host.bounds.height, height(of: model, maxHeight: .infinity))
      XCTAssertEqual(page.cutOffTexts, [])
    }
  }

  func testTheLastEntryIsReachedByScrollingOnALowScreen() async throws {
    let model = await model(Self.website)
    XCTAssertGreaterThan(height(of: model, maxHeight: .infinity), Self.lowRoom)
    XCTAssertEqual(height(of: model, maxHeight: Self.lowRoom), Self.lowRoom)
    let page = try open(model, maxHeight: Self.lowRoom, "low")
    defer { page.close() }
    let title = try titleFrame(in: page)
    XCTAssertTrue(page.host.bounds.contains(title))
    let list = try XCTUnwrap(scrollView(in: page.host), "The panel does not scroll")
    let visible = list.convert(list.bounds, to: nil)
    XCTAssertFalse(visible.intersects(title), "The title is not a part of the list")
    XCTAssertFalse(visible.contains(try XCTUnwrap(page.element(Self.lastEntry)).frame))

    let end = try XCTUnwrap(list.documentView).frame.height - list.contentView.bounds.height
    list.contentView.scroll(to: NSPoint(x: 0, y: end))
    list.reflectScrolledClipView(list.contentView)
    page.settle()
    try save(page, "low-end")
    XCTAssertTrue(visible.contains(try XCTUnwrap(page.element(Self.lastEntry)).frame))
    XCTAssertEqual(try titleFrame(in: page), title, "The title stays in place")
  }

  func testAnErrorIsSeenWithoutScrolling() async throws {
    let model = await model(Self.website)
    await model.setPermission(.camera, allowed: true)
    let failure = try XCTUnwrap(model.failure)
    let page = try open(model, maxHeight: Self.lowRoom, "low-error")
    defer { page.close() }
    let text = try XCTUnwrap(page.elements.first { $0.text == failure })
    XCTAssertTrue(page.host.bounds.contains(text.frame))
  }

  func testTheRoomIsTheLargerPartOfTheScreen() {
    let screen = NSRect(x: 0, y: 50, width: 1000, height: 600)
    let high = NSRect(x: 100, y: 580, width: 28, height: 28)
    let low = NSRect(x: 100, y: 150, width: 28, height: 28)
    XCTAssertEqual(SiteControlsPanel.room(beside: high, on: screen), 530 - 30)
    XCTAssertEqual(SiteControlsPanel.room(beside: low, on: screen), 472 - 30)
  }

  // MARK: - The panel

  private func model(_ address: String) async -> SiteControlsModel {
    let target = SiteControlTarget(
      tabID: UUID(), profileID: UUID(), url: URL(string: address)!)
    let model = SiteControlsModel(target: target, backend: backend)
    await model.load()
    return model
  }

  private func panel(_ model: SiteControlsModel, maxHeight: CGFloat) -> some View {
    SiteControlsPanel(
      model: model,
      extensions: ExtensionManagerModel(profileID: model.target.profileID, extensions: []),
      profileName: "Work",
      actions: SiteControlsPanelActions(
        runExtension: { _ in }, addExtensions: {}, showCertificate: {}, showDeveloperTools: {},
        close: {}),
      maxHeight: maxHeight
    )
    .environment(\.siteControlsRefreshesOnAppear, false)
    .background(Color(nsColor: .windowBackgroundColor))
    .environment(
      \.layoutDirection,
      BrowserLanguage.currentLaunchLanguage.isRightToLeft ? .rightToLeft : .leftToRight)
  }

  private func height(of model: SiteControlsModel, maxHeight: CGFloat) -> CGFloat {
    let page = UnseenPage(
      panel(model, maxHeight: maxHeight), size: NSSize(width: 320, height: Self.lowRoom))
    defer { page.close() }
    return page.host.fittingSize.height
  }

  /// macOS gives the panel its own height, but no more than the room.
  private func open(
    _ model: SiteControlsModel, maxHeight: CGFloat, _ name: String
  ) throws -> UnseenPage {
    let height = min(height(of: model, maxHeight: maxHeight), maxHeight)
    func page(_ appearance: NSAppearance.Name) -> UnseenPage {
      UnseenPage(
        panel(model, maxHeight: maxHeight)
          .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light),
        size: NSSize(width: 320, height: height), appearance: appearance)
    }
    let dark = page(.darkAqua)
    try save(dark, "\(name)-dark")
    dark.close()
    let light = page(.aqua)
    try save(light, name)
    return light
  }

  private func save(_ page: UnseenPage, _ name: String) throws {
    guard let path = ProcessInfo.processInfo.environment["SHAAR_SITE_CONTROLS_CAPTURE"] else {
      return
    }
    let folder = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let language = BrowserLanguage.currentLaunchLanguage.localeIdentifier
    _ = try VisualCapture.render(page.host, to: folder.appending(path: "\(name)-\(language).png"))
  }

  // MARK: - Reading

  private func titleFrame(in page: UnseenPage) throws -> NSRect {
    try XCTUnwrap(page.elements.first { $0.text == "mail.example" }).frame
  }

  private func scrollView(in view: NSView) -> NSScrollView? {
    view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView(in:)).first
  }

  private final class Backend: SiteControlBackend {
    private struct Refused: Error {}

    func security(of target: SiteControlTarget) -> SiteSecurity {
      target.origin == nil ? .unavailable : .secure
    }
    func permissionValues(for target: SiteControlTarget) async throws -> [SitePermission:
      SitePermissionValue]
    {
      Dictionary(uniqueKeysWithValues: SitePermission.allCases.map { ($0, .ask) })
    }
    func setPermission(_ permission: SitePermission, allowed: Bool, for target: SiteControlTarget)
      async throws
    { throw Refused() }
    func perform(_ action: SiteAction, for target: SiteControlTarget) async throws {}
    func certificateChain(for target: SiteControlTarget) async throws -> [SecCertificate] { [] }
  }
}
