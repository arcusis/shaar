// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// Print and Save Page in private windows (#4098).
@Suite @MainActor
struct PrivatePageOutputTests {
  private let page = URL(string: "https://example.com/article")!

  @Test func privateWindowsOfferPrintAndSavePage() throws {
    let fixture = try PageOutputFixture()
    fixture.store.perform(.open(page))

    for command in [BrowserMenuCommand.print, .savePage] {
      #expect(PrivateBrowserHost.supportsPrivateCommand(command))
      #expect(PrivateBrowserHost.windowCanPerform(command, store: fixture.store))
      fixture.store.showCommand()
      #expect(!PrivateBrowserHost.windowCanPerform(command, store: fixture.store))
      fixture.store.dismissCommand()
      fixture.runtime.isSupported = false
      #expect(!PrivateBrowserHost.windowCanPerform(command, store: fixture.store))
      fixture.runtime.isSupported = true
    }
  }

  @Test func savePageNeedsAPageThatCanBeSaved() throws {
    let fixture = try PageOutputFixture()
    #expect(fixture.store.session.selectedPage?.tab.url.absoluteString == "about:blank")
    #expect(!PrivateBrowserHost.windowCanPerform(.savePage, store: fixture.store))
  }

  @Test func theAddressFieldIsEmptyOnTheStartPageAndHasTheAddressOfAPage() throws {
    let fixture = try PageOutputFixture()
    fixture.store.showAddressEditor()
    #expect(fixture.store.commandQuery.isEmpty)
    #expect(fixture.store.commandEditsCurrentURL)

    fixture.store.dismissCommand()
    fixture.store.perform(.open(page))
    fixture.store.showAddressEditor()
    #expect(fixture.store.commandQuery == page.absoluteString)
  }

  @Test func bothUseTheTabWindowAndContextOfThePrivateWindow() throws {
    let fixture = try PageOutputFixture()
    fixture.store.perform(.open(page))
    let tab = try #require(fixture.store.session.selectedPage?.tab.id)
    let file = URL(fileURLWithPath: "/tmp/article.mhtml")

    #expect(fixture.session.printPage(tab))
    #expect(fixture.session.savePage(tab, to: file, format: .singleFile))
    let owner = [tab.uuidString, "private-window", "private-context"]
    #expect(fixture.runtime.printed == [owner])
    #expect(fixture.runtime.saved == [owner + [file.path, "2"]])
    #expect(fixture.runtime.regularCalls == 0)

    fixture.runtime.isSupported = false
    #expect(!fixture.session.printPage(tab))
    #expect(!fixture.session.savePage(tab, to: file, format: .htmlOnly))
  }

  @Test func thePageMenuPrintsTheSelectedPrivateTabOnly() throws {
    let fixture = try PageOutputFixture()
    fixture.store.perform(.open(page))
    let tab = try #require(fixture.store.session.selectedPage?.tab.id)
    let host = NSHostingView(rootView: BrowserWindow(store: fixture.store))
    host.frame = NSRect(x: 0, y: 0, width: 1000, height: 720)
    host.layoutSubtreeIfNeeded()
    let actions = try #require(pageContainer(in: host)?.contextMenuActions)

    #expect(actions.canPrint())
    actions.printPage()
    #expect(fixture.runtime.printed == [[tab.uuidString, "private-window", "private-context"]])

    fixture.store.openTab()
    #expect(!fixture.session.canPrint(tab))
  }

  @Test func aTabTheEngineDoesNotOwnIsRefused() {
    let runtime = ARCShaarRuntime()
    let file = URL(fileURLWithPath: "/tmp/article.html")
    #expect(!runtime.printPrivateTabID("tab", windowID: "window", contextID: "context"))
    #expect(
      !runtime.savePage(
        privateTabID: "tab", windowID: "window", contextID: "context", to: file, format: .htmlOnly))
  }

  private func pageContainer(in view: NSView) -> ChromiumPageContainerView? {
    (view as? ChromiumPageContainerView)
      ?? view.subviews.lazy.compactMap { self.pageContainer(in: $0) }.first
  }
}

@MainActor
private final class PageOutputFixture {
  let runtime = PageOutputRuntime()
  let store: BrowserStore
  let session: PrivatePageSession

  init() throws {
    let tab = UUID()
    store = BrowserStore(
      privateSession: try BrowserSession.privateWindow(sourceProfileID: UUID(), firstTabID: tab))
    session = PrivatePageSession(
      runtime: runtime, contextID: "private-context", windowID: "private-window",
      firstTabID: tab, store: store)
  }
}

private final class PageOutputRuntime: ARCShaarRuntime, @unchecked Sendable {
  var isSupported = true
  var printed: [[String]] = []
  var saved: [[String]] = []
  var regularCalls = 0

  override func supportsNativePrint() -> Bool { isSupported }
  override func supportsSavePage() -> Bool { isSupported }

  override func printPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    guard isSupported else { return false }
    printed.append([tabID, windowID, contextID])
    return true
  }

  override func savePage(
    privateTabID tabID: String, windowID: String, contextID: String, to fileURL: URL,
    format: ARCSavePageFormat
  ) -> Bool {
    guard isSupported else { return false }
    saved.append([tabID, windowID, contextID, fileURL.path, "\(format.rawValue)"])
    return true
  }

  override func printTabID(_ tabID: String, windowID: String, profileID: String) -> Bool {
    regularCalls += 1
    return false
  }

  override func savePage(
    tabID: String, windowID: String, profileID: String, to fileURL: URL,
    format: ARCSavePageFormat
  ) -> Bool {
    regularCalls += 1
    return false
  }

  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {}
  override func selectPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    true
  }
}
