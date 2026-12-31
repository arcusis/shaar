// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import Testing
import WebKit

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct WebKitDownloadsTests {
  private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private func names(in folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
  }

  // MARK: File names and places

  @Test(arguments: [
    ("film.mp4", "film.mp4"), ("../../.zshrc", "_._.._.zshrc"), ("a/b\\c:d.txt", "a_b_c_d.txt"),
    (".hidden", "_hidden"), ("  spaced.txt . ", "spaced.txt"), ("", "download"),
    ("..", "download"), ("line\nbreak\u{0}.txt", "line_break_.txt"),
    ("invoice\u{202E}fdp.app", "invoice_fdp.app"), ("סרט.mp4", "סרט.mp4"),
  ])
  func aSuggestedNameBecomesOneVisibleFile(_ suggested: String, _ expected: String) {
    let name = WebKitDownloadFile.safeName(suggested)
    #expect(name == expected)
    #expect(!name.hasPrefix(".") && !name.contains("/"))
  }

  @Test func aLongNameKeepsItsExtension() {
    let name = WebKitDownloadFile.safeName(String(repeating: "ש", count: 400) + ".mp4")
    #expect(name.utf8.count <= 240)
    #expect(name.hasSuffix("ש.mp4"))
  }

  @Test func aDownloadNeverReplacesAFileOrFollowsALink() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data().write(to: folder.appending(path: "film.mp4"))
    try FileManager.default.createSymbolicLink(
      at: folder.appending(path: "film (1).mp4"),
      withDestinationURL: folder.appending(path: "missing/elsewhere"))
    let free = WebKitDownloadFile.freeURL(named: "film.mp4", in: folder)
    #expect(free?.lastPathComponent == "film (2).mp4")
  }

  @Test func aFinishedFileIsMarkedAsComingFromTheWeb() throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let partial = folder.appending(path: "film.mp4.part")
    try Data("film".utf8).write(to: partial)
    let file = try WebKitDownloadFile.finish(
      partial: partial, name: "film.mp4", source: URL(string: "https://player.example/film"))
    #expect(try names(in: folder) == ["film.mp4"])
    let mark = try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
    #expect(
      mark?[kLSQuarantineTypeKey as String] as? String == kLSQuarantineTypeWebDownload as String)
  }

  // MARK: Real downloads

  @Test func downloadsOfOneNameInTheSameMomentGetPlacesOfTheirOwn() async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = try WebKitTabFixture()
    fixture.runtime.downloadsFolder = folder
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    let page = try await fixture.open()
    let server = try LoopbackFileServer()
    let file = try await server.url()
    let downloads = fixture.engine.webKitTabs.downloads
    for _ in 0..<3 {
      page.view.startDownload(using: URLRequest(url: file)) {
        downloads.start($0, profileID: fixture.profileID)
      }
    }
    try await waitUntil("Each download has a file") {
      (try? names(in: folder)) == ["film (1).bin.part", "film (2).bin.part", "film.bin.part"]
    }
    await downloads.endAll()
  }

  /// The tab of a link that leads to a file closes, and the download goes on.
  @Test(arguments: [nil, NSEvent.ModifierFlags.command, [.command, .shift]])
  func aTabThatWasOpenedOnlyForAFileCloses(click: NSEvent.ModifierFlags?) async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = try WebKitTabFixture()
    fixture.runtime.downloadsFolder = folder
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    let page = try await fixture.open()
    let server = try LoopbackFileServer()
    let file = try await server.url()
    let tabs = fixture.store.session.selectedSpace.tabs
    if let click {
      try await fixture.click(linkTo: file, in: page, with: click)
      #expect(page.address.path == "/links")
    } else {
      _ = try await page.view.evaluateJavaScript("void open('\(file.absoluteString)')")
    }
    try await waitUntil("The download begins") {
      fixture.engine.downloads.items(in: fixture.profileID).first?.receivedBytes ?? 0 > 0
    }
    try await waitUntil("The empty tab closes") {
      fixture.engine.webKitTabs.ids == [fixture.tab.id]
    }
    #expect(fixture.store.session.selectedSpace.tabs.map(\.id) == tabs.map(\.id))
    #expect(fixture.store.session.selectedPage?.tab.id == fixture.tab.id)
    #expect(page.view.url?.path != file.path)
    #expect(fixture.engine.downloads.items(in: fixture.profileID).first?.state == .downloading)
    await fixture.engine.webKitTabs.downloads.endAll()
  }

  @Test func aPopupThatItsOpenerWroteStaysWhenItLeadsToAFile() async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = try WebKitTabFixture()
    fixture.runtime.downloadsFolder = folder
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    let page = try await fixture.open()
    let server = try LoopbackFileServer()
    let file = try await server.url()
    _ = try await page.view.evaluateJavaScript(
      """
      const popup = open('about:blank');
      popup.document.write('<title>Thanks</title><p>Your file is on its way</p>');
      popup.document.close();
      setTimeout(() => { popup.location = '\(file.absoluteString)' }, 300);
      0
      """)
    try await waitUntil("The download begins") {
      fixture.engine.downloads.items(in: fixture.profileID).first?.receivedBytes ?? 0 > 0
    }
    #expect(fixture.engine.webKitTabs.ids.count == 2)
    await fixture.engine.webKitTabs.downloads.endAll()
  }

  @Test func aPausedDownloadContinuesAndLandsInTheProfilesFolder() async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = try WebKitTabFixture()
    fixture.runtime.downloadsFolder = folder
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    let page = try await fixture.open()
    let server = try LoopbackFileServer()
    let file = try await server.url()
    page.load(file)
    let downloads = fixture.engine.downloads
    try await waitUntil("Part of the file arrives") {
      downloads.items(in: fixture.profileID).first?.receivedBytes ?? 0 > 0
    }
    let started = try #require(downloads.items(in: fixture.profileID).first)
    #expect(started.state == .downloading)
    #expect(started.filename == "film.bin")
    #expect(started.totalBytes == Int64(LoopbackFileServer.body.count))
    #expect(try names(in: folder) == ["film.bin.part"])
    #expect(fixture.store.rendererFailures.isEmpty)

    let perform = { (action: DownloadAction) in
      #expect(
        downloads.perform(
          action, id: started.id, profileID: fixture.profileID,
          selectedProfileID: fixture.profileID))
    }
    let current = { downloads.items(in: fixture.profileID).first }
    perform(.pause)
    try await waitUntil("The download pauses") { current()?.paused == true }

    // The engine's own list replaces the rows and must not lose this one.
    fixture.runtime.onDownloadsRestored?(fixture.profileID.uuidString, [])
    #expect(current()?.id == started.id)

    perform(.resume)
    try await waitUntil("The download finishes") { current()?.state == .finished }
    #expect(try names(in: folder) == ["film.bin"])
    let saved = try #require(current()?.fileURL)
    #expect(try Data(contentsOf: saved) == LoopbackFileServer.body)
    #expect(BrowserEngine.validatedDownloadURL(saved, in: folder) != nil)
    #expect(
      try saved.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil)
    perform(.remove)
    try await waitUntil("The row goes away") { current() == nil }
    #expect(try names(in: folder) == ["film.bin"])
    let webKitDownloads = fixture.engine.webKitTabs.downloads
    #expect(webKitDownloads.resumeViews[fixture.profileID] != nil)
    await webKitDownloads.endAll()
    #expect(webKitDownloads.resumeViews.isEmpty)
  }

  @Test func cancellingLeavesNoFile() async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = try WebKitTabFixture()
    fixture.runtime.downloadsFolder = folder
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    let page = try await fixture.open()
    let server = try LoopbackFileServer()
    page.load(try await server.url())
    let current = { fixture.engine.downloads.items(in: fixture.profileID).first }
    try await waitUntil("The download starts") { current()?.receivedBytes ?? 0 > 0 }
    let id = try #require(current()?.id)
    #expect(await fixture.engine.webKitTabs.downloads.perform(.cancel, id: id))
    #expect(current()?.state == .cancelled)
    #expect(try names(in: folder).isEmpty)
  }

  /// Starts a download that stops halfway, and runs two commands on it at the same time.
  private func runTogether(
    _ first: DownloadAction, _ second: DownloadAction, after earlier: DownloadAction? = nil,
    then check: (WebKitTabFixture, BrowserDownload?, URL) async throws -> Void
  ) async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = try WebKitTabFixture()
    fixture.runtime.downloadsFolder = folder
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    let page = try await fixture.open()
    let server = try LoopbackFileServer()
    page.load(try await server.url())
    let current = { fixture.engine.downloads.items(in: fixture.profileID).first }
    try await waitUntil("The download starts") { current()?.receivedBytes ?? 0 > 0 }
    let id = try #require(current()?.id)
    let downloads = fixture.engine.webKitTabs.downloads
    if let earlier { #expect(await downloads.perform(earlier, id: id)) }
    async let one = downloads.perform(first, id: id)
    async let two = downloads.perform(second, id: id)
    _ = await (one, two)
    try await check(fixture, current(), folder)
    withExtendedLifetime(server) {}
  }

  @Test func cancellingWinsOverAPauseThatHasNotEnded() async throws {
    try await runTogether(.pause, .cancel) { _, item, folder in
      #expect(item?.state == .cancelled)
      #expect(item?.paused == false)
      let left = try names(in: folder)
      #expect(left.isEmpty)
    }
  }

  @Test func resumingTwiceContinuesTheSameFile() async throws {
    try await runTogether(.resume, .resume, after: .pause) { fixture, item, folder in
      #expect(item?.receivedBytes ?? 0 > 0)
      try await waitUntil("The download finishes") {
        fixture.engine.downloads.items(in: fixture.profileID).first?.state == .finished
      }
      #expect(try names(in: folder) == ["film.bin"])
      #expect(
        try Data(contentsOf: folder.appending(path: "film.bin")) == LoopbackFileServer.body)
    }
  }

  @Test func removingARunningDownloadStopsIt() async throws {
    try await runTogether(.remove, .pause) { _, item, folder in
      #expect(item == nil)
      let left = try names(in: folder)
      #expect(left.isEmpty)
    }
  }

  @Test(arguments: ["file", "cut"])
  func closingTheWindowLeavesNoPartOfAFile(_ path: String) async throws {
    let folder = try folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = try WebKitTabFixture()
    fixture.runtime.downloadsFolder = folder
    fixture.store.preferences.setHttpsOnlyMode(false, for: fixture.profileID)
    let page = try await fixture.open()
    let server = try LoopbackFileServer()
    page.load(try await server.url().deletingLastPathComponent().appending(path: path))
    let expected: DownloadState = path == "cut" ? .failed : .downloading
    try await waitUntil("Part of the file arrives") {
      let item = fixture.engine.downloads.items(in: fixture.profileID).first
      let files = try? names(in: folder)
      return item?.state == expected && files == ["film.bin.part"]
    }
    fixture.runtime.onWindowClosed?(fixture.engine.windowID, false)
    // A delayed session update must not reopen a tab after its window closed.
    fixture.engine.reconcile()
    #expect(fixture.engine.isClosed)
    try await waitUntil("The part of the file goes away") { try! names(in: folder).isEmpty }
    #expect(fixture.engine.webKitTabs.ids.isEmpty)
  }

  @Test func aDownloadWithoutAFolderFails() async throws {
    let fixture = try WebKitTabFixture()
    let page = try await fixture.open("<a download='notes.txt' href='data:text/plain,hi'>Save</a>")
    _ = try await page.view.evaluateJavaScript("document.querySelector('a').click(); 0")
    let current = { fixture.engine.downloads.items(in: fixture.profileID).first }
    try await waitUntil("The failure shows") { current()?.state == .failed }
    #expect(current()?.filename == "notes.txt")
  }

  @Test func onlyAnAttachmentHeaderForcesADownload() throws {
    let url = try #require(URL(string: "https://player.example/"))
    let response = { (value: String) in
      HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Disposition": value])!
    }
    #expect(WebKitPage.isAttachment(response("Attachment; filename=a.txt")))
    #expect(!WebKitPage.isAttachment(response("inline; filename=\"attachment\"")))
    #expect(
      !WebKitPage.isAttachment(
        URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)))
  }
}
