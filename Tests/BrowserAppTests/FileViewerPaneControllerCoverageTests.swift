// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct FileViewerPaneControllerCoverageTests {
  private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(
      path: "shaar-fv-cov-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeFile(in dir: URL, name: String, data: Data = Data("fixture".utf8)) throws -> URL
  {
    let file = dir.appending(path: name)
    try data.write(to: file)
    return file.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeSparseFile(in dir: URL, name: String, byteCount: Int64) throws -> URL {
    let file = dir.appending(path: name)
    FileManager.default.createFile(atPath: file.path, contents: nil)
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.truncate(atOffset: UInt64(byteCount))
    return file.resolvingSymlinksInPath().standardizedFileURL
  }

  private func makeFixture(
    session: BrowserSession = .fresh(),
    isPrivate: Bool = false,
    windowID: String = "fv-cov-window",
    runtime: FileViewerCoverageSpyRuntime = FileViewerCoverageSpyRuntime()
  ) throws -> (store: BrowserStore, engine: BrowserEngine, runtime: FileViewerCoverageSpyRuntime) {
    runtime.openWindowIDs.insert(windowID)
    let store =
      isPrivate ? BrowserStore(privateSession: session) : BrowserStore(session: session)
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: runtime), windowID: windowID, store: store,
      presentsNativePanels: false)
    return (store, engine, runtime)
  }

  private func waitUntil(
    timeoutSeconds: Double = 3.0,
    _ condition: @escaping @MainActor () -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
    while ContinuousClock.now < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  // MARK: - 1. FileViewerKind Classification, Caps & UTF-8 Sampling

  @Test func fileViewerKindClassifiesEveryExtensionAndCaseInsensitivity() {
    for ext in FileViewerKind.chromiumMediaAndDocumentExtensions {
      #expect(FileViewerKind.baseEngine(forExtension: ext) == .chromium)
      #expect(FileViewerKind.baseEngine(forExtension: ext.uppercased()) == .chromium)
      #expect(FileViewerKind.canOpenAsTab(forExtension: ext))
      #expect(FileViewerKind.narrowWindowAction(forExtension: ext) == .openAsTab)
      #expect(FileViewerKind.sizeLimitBytes(forExtension: ext) == nil)
    }

    for ext in FileViewerKind.chromiumTextExtensions {
      #expect(FileViewerKind.baseEngine(forExtension: ext) == .chromium)
      #expect(FileViewerKind.baseEngine(forExtension: ext.uppercased()) == .chromium)
      #expect(FileViewerKind.canOpenAsTab(forExtension: ext))
      #expect(FileViewerKind.narrowWindowAction(forExtension: ext) == .openAsTab)
      #expect(FileViewerKind.sizeLimitBytes(forExtension: ext) == FileViewerKind.textSizeLimitBytes)
    }

    for ext in FileViewerKind.activeWebDocumentExtensions {
      #expect(FileViewerKind.baseEngine(forExtension: ext) == .message(.activeWebDocument))
      #expect(
        FileViewerKind.baseEngine(forExtension: ext.uppercased()) == .message(.activeWebDocument))
      #expect(FileViewerKind.canOpenAsTab(forExtension: ext))
      #expect(FileViewerKind.narrowWindowAction(forExtension: ext) == .openAsTab)
      #expect(FileViewerKind.sizeLimitBytes(forExtension: ext) == nil)
    }

    for ext in FileViewerKind.plainTextExtensions {
      #expect(FileViewerKind.baseEngine(forExtension: ext) == .plainText)
      #expect(FileViewerKind.baseEngine(forExtension: ext.uppercased()) == .plainText)
      #expect(FileViewerKind.canOpenAsTab(forExtension: ext))
      #expect(FileViewerKind.narrowWindowAction(forExtension: ext) == .openAsTab)
      #expect(FileViewerKind.sizeLimitBytes(forExtension: ext) == FileViewerKind.textSizeLimitBytes)
    }

    for ext in FileViewerKind.officeAndIWorkExtensions {
      #expect(FileViewerKind.baseEngine(forExtension: ext) == .quickLook)
      #expect(FileViewerKind.baseEngine(forExtension: ext.uppercased()) == .quickLook)
      #expect(!FileViewerKind.canOpenAsTab(forExtension: ext))
      #expect(FileViewerKind.narrowWindowAction(forExtension: ext) == .openInDefaultApp)
      #expect(
        FileViewerKind.sizeLimitBytes(forExtension: ext) == FileViewerKind.officeSizeLimitBytes)
    }

    for ext in FileViewerKind.quickLookMediaExtensions {
      #expect(FileViewerKind.baseEngine(forExtension: ext) == .quickLook)
      #expect(FileViewerKind.baseEngine(forExtension: ext.uppercased()) == .quickLook)
      #expect(!FileViewerKind.canOpenAsTab(forExtension: ext))
      #expect(FileViewerKind.narrowWindowAction(forExtension: ext) == .openInDefaultApp)
      #expect(FileViewerKind.sizeLimitBytes(forExtension: ext) == nil)
    }

    let unsupported = [
      "zip", "dmg", "pkg", "app", "sh", "command", "jar", "ts", "tsx", "swift", "exe", "bin", "",
    ]
    for ext in unsupported {
      #expect(FileViewerKind.baseEngine(forExtension: ext) == .message(.unsupported))
      #expect(!FileViewerKind.canOpenAsTab(forExtension: ext))
      #expect(FileViewerKind.narrowWindowAction(forExtension: ext) == .revealInFinder)
      #expect(FileViewerKind.sizeLimitBytes(forExtension: ext) == nil)
    }
  }

  @Test func utf8TextSampleValidationHandlesEmptyNulValidAndTruncatedMultibyteBoundaries() {
    #expect(FileViewerKind.isValidUTF8TextSample(Data()))
    #expect(!FileViewerKind.isValidUTF8TextSample(Data([0x41, 0x00, 0x42])))
    #expect(FileViewerKind.isValidUTF8TextSample(Data("Hello שלום 😀".utf8)))

    // Pure invalid UTF-8 bytes fail regardless of truncation flag.
    let invalidBytes = Data([0xFF, 0xFE, 0xFD, 0xFC, 0xFB])
    #expect(!FileViewerKind.isValidUTF8TextSample(invalidBytes, wasTruncated: false))
    #expect(!FileViewerKind.isValidUTF8TextSample(invalidBytes, wasTruncated: true))

    // 2-byte UTF-8 ("é" = C3 A9) split after 1 byte.
    let split2 = Data([0x41, 0xC3])
    #expect(!FileViewerKind.isValidUTF8TextSample(split2, wasTruncated: false))
    #expect(FileViewerKind.isValidUTF8TextSample(split2, wasTruncated: true))

    // 3-byte UTF-8 ("€" = E2 82 AC) split after 1 or 2 bytes.
    let split3a = Data([0x41, 0xE2])
    let split3b = Data([0x41, 0xE2, 0x82])
    #expect(!FileViewerKind.isValidUTF8TextSample(split3a, wasTruncated: false))
    #expect(FileViewerKind.isValidUTF8TextSample(split3a, wasTruncated: true))
    #expect(!FileViewerKind.isValidUTF8TextSample(split3b, wasTruncated: false))
    #expect(FileViewerKind.isValidUTF8TextSample(split3b, wasTruncated: true))

    // 4-byte UTF-8 ("😀" = F0 9F 98 80) split after 1, 2, or 3 bytes.
    let split4 = Data([0x41, 0xF0, 0x9F, 0x98])
    #expect(!FileViewerKind.isValidUTF8TextSample(split4, wasTruncated: false))
    #expect(FileViewerKind.isValidUTF8TextSample(split4, wasTruncated: true))

    // Short 1-byte invalid sequence exercises min(3, data.count) and returns true when empty after trim.
    #expect(FileViewerKind.isValidUTF8TextSample(Data([0xC3]), wasTruncated: true))
  }

  @Test func resolveHandlesNonFileMissingDirectoryUnreadablePackagesSymlinksLimitsAndPlainText()
    async throws
  {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    // Non-file URL.
    let webURL = URL(string: "https://example.com/report.pdf")!
    let webRes = await FileViewerKind.resolve(webURL, defaultAppNameProvider: { _ in "Shaar" })
    #expect(webRes.engine == .message(.unsupported))
    #expect(webRes.byteCount == nil)
    #expect(webRes.defaultAppName == "Shaar")

    // Missing files (office vs non-office).
    let missingPDF = dir.appending(path: "missing.pdf")
    let missingPDFRes = await FileViewerKind.resolve(
      missingPDF, defaultAppNameProvider: { _ in nil })
    #expect(missingPDFRes.engine == .message(.missing))
    #expect(!missingPDFRes.isOfficeOrIWork)

    let missingDocx = dir.appending(path: "missing.docx")
    let missingDocxRes = await FileViewerKind.resolve(
      missingDocx, defaultAppNameProvider: { _ in "Pages" })
    #expect(missingDocxRes.engine == .message(.missing))
    #expect(missingDocxRes.isOfficeOrIWork)
    #expect(missingDocxRes.defaultAppName == "Pages")

    // Regular directory (non-package) -> unreadable.
    let subDir = dir.appending(path: "folder")
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    let dirRes = await FileViewerKind.resolve(subDir, defaultAppNameProvider: { _ in nil })
    #expect(dirRes.engine == .message(.unreadable))

    // Unreadable file (chmod 000).
    let lockedFile = try makeFile(in: dir, name: "locked.txt", data: Data("secret".utf8))
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedFile.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o644], ofItemAtPath: lockedFile.path)
    }
    let lockedRes = await FileViewerKind.resolve(lockedFile, defaultAppNameProvider: { _ in nil })
    #expect(lockedRes.engine == .message(.unreadable))

    // iWork .pages package directory (small -> quickLook, >100 MB -> tooLarge).
    let pagesPkg = dir.appending(path: "notes.pages")
    let pagesDataDir = pagesPkg.appending(path: "Data")
    try FileManager.default.createDirectory(at: pagesDataDir, withIntermediateDirectories: true)
    _ = try makeFile(in: pagesPkg, name: "index.xml", data: Data("<doc/>".utf8))
    _ = try makeFile(in: pagesDataDir, name: "body.txt", data: Data("hello pages".utf8))
    let pagesRes = await FileViewerKind.resolve(pagesPkg, defaultAppNameProvider: { _ in "Pages" })
    #expect(pagesRes.engine == .quickLook)
    #expect(pagesRes.isOfficeOrIWork)
    #expect((pagesRes.byteCount ?? 0) > 0)

    let hugePkg = dir.appending(path: "huge.numbers")
    try FileManager.default.createDirectory(at: hugePkg, withIntermediateDirectories: true)
    _ = try makeSparseFile(
      in: hugePkg, name: "big.bin", byteCount: FileViewerKind.officeSizeLimitBytes + 4096)
    let hugePkgRes = await FileViewerKind.resolve(hugePkg, defaultAppNameProvider: { _ in nil })
    if case .message(.tooLarge(let bytes, let limit)) = hugePkgRes.engine {
      #expect(bytes > FileViewerKind.officeSizeLimitBytes)
      #expect(limit == FileViewerKind.officeSizeLimitBytes)
    } else {
      Issue.record("Expected tooLarge for oversized iWork package, got \(hugePkgRes.engine)")
    }

    // Symlink to valid file and broken symlink.
    let targetTxt = try makeFile(in: dir, name: "real.txt", data: Data("symlink target".utf8))
    let goodLink = dir.appending(path: "link.txt")
    try FileManager.default.createSymbolicLink(at: goodLink, withDestinationURL: targetTxt)
    let goodLinkRes = await FileViewerKind.resolve(goodLink, defaultAppNameProvider: { _ in nil })
    #expect(goodLinkRes.engine == .message(.unreadable))

    let brokenLink = dir.appending(path: "broken.txt")
    try FileManager.default.createSymbolicLink(
      at: brokenLink, withDestinationURL: dir.appending(path: "does-not-exist.txt"))
    let brokenLinkRes = await FileViewerKind.resolve(
      brokenLink, defaultAppNameProvider: { _ in nil })
    #expect(brokenLinkRes.engine == .message(.missing))

    // Active web document (.html) and unsupported (.zip).
    let htmlFile = try makeFile(in: dir, name: "index.html", data: Data("<h1>Hi</h1>".utf8))
    let htmlRes = await FileViewerKind.resolve(htmlFile, defaultAppNameProvider: { _ in nil })
    #expect(htmlRes.engine == .message(.activeWebDocument))
    #expect(htmlRes.byteCount == 11)

    let zipFile = try makeFile(in: dir, name: "archive.zip", data: Data([0x50, 0x4B, 0x03, 0x04]))
    let zipRes = await FileViewerKind.resolve(zipFile, defaultAppNameProvider: { _ in nil })
    #expect(zipRes.engine == .message(.unsupported))
    #expect(zipRes.byteCount == 4)

    // Size limits for text (>10 MB) and office (>100 MB).
    let bigText = try makeSparseFile(
      in: dir, name: "huge.txt", byteCount: FileViewerKind.textSizeLimitBytes + 1)
    let bigTextRes = await FileViewerKind.resolve(bigText, defaultAppNameProvider: { _ in nil })
    #expect(
      bigTextRes.engine
        == .message(
          .tooLarge(
            byteCount: FileViewerKind.textSizeLimitBytes + 1,
            limitBytes: FileViewerKind.textSizeLimitBytes)))

    let bigOffice = try makeSparseFile(
      in: dir, name: "huge.docx", byteCount: FileViewerKind.officeSizeLimitBytes + 1)
    let bigOfficeRes = await FileViewerKind.resolve(bigOffice, defaultAppNameProvider: { _ in nil })
    #expect(
      bigOfficeRes.engine
        == .message(
          .tooLarge(
            byteCount: FileViewerKind.officeSizeLimitBytes + 1,
            limitBytes: FileViewerKind.officeSizeLimitBytes)))

    // PlainText (.xml): valid, >64 KB with split multibyte at 64 KB boundary, NUL byte, invalid UTF-8.
    let validXML = try makeFile(in: dir, name: "ok.xml", data: Data("<root>ok</root>".utf8))
    let validXMLRes = await FileViewerKind.resolve(validXML, defaultAppNameProvider: { _ in nil })
    #expect(validXMLRes.engine == .plainText)

    var boundaryData = Data(repeating: 0x61, count: FileViewerKind.utf8SampleByteCount - 1)
    boundaryData.append(contentsOf: [0xC3, 0xA9])  // "é" straddles the 64 KB sample boundary
    boundaryData.append(Data("</x>".utf8))
    let boundaryXML = try makeFile(in: dir, name: "boundary.xml", data: boundaryData)
    let boundaryXMLRes = await FileViewerKind.resolve(
      boundaryXML, defaultAppNameProvider: { _ in nil })
    #expect(boundaryXMLRes.engine == .plainText)

    let nulXML = try makeFile(in: dir, name: "nul.xml", data: Data([0x3C, 0x00, 0x3E]))
    let nulXMLRes = await FileViewerKind.resolve(nulXML, defaultAppNameProvider: { _ in nil })
    #expect(nulXMLRes.engine == .message(.unreadable))

    let badUTF8XML = try makeFile(in: dir, name: "bad.xml", data: Data([0xFF, 0xFE, 0xFD]))
    let badUTF8XMLRes = await FileViewerKind.resolve(
      badUTF8XML, defaultAppNameProvider: { _ in nil })
    #expect(badUTF8XMLRes.engine == .message(.unreadable))

    // CSV truncation banner threshold.
    let smallCSV = try makeFile(in: dir, name: "small.csv", data: Data("a,b\n1,2\n".utf8))
    let smallCSVRes = await FileViewerKind.resolve(smallCSV, defaultAppNameProvider: { _ in nil })
    #expect(smallCSVRes.engine == .quickLook)
    #expect(!smallCSVRes.isCSVTruncatedPreview)

    let largeCSV = try makeSparseFile(
      in: dir, name: "large.csv", byteCount: FileViewerKind.csvPartialBannerThresholdBytes + 10)
    let largeCSVRes = await FileViewerKind.resolve(largeCSV, defaultAppNameProvider: { _ in nil })
    #expect(largeCSVRes.engine == .quickLook)
    #expect(largeCSVRes.isCSVTruncatedPreview)

    // Exercise defaultAppName(for:) directly on a real file.
    _ = FileViewerKind.defaultAppName(for: targetTxt)
  }

  // MARK: - 2. State Properties & Layout Math

  @Test func paneStatePropertiesAndLayoutWidthClamping() {
    let profileID = UUID()
    let url = URL(fileURLWithPath: "/tmp/sample.pdf")
    let item = FileViewerItem(id: "id-1", url: url, profileID: profileID)
    #expect(item.filename == "sample.pdf")
    let namedItem = FileViewerItem(
      id: "id-2", url: url, filename: "Custom Name.pdf", fileSize: 123, date: Date(),
      profileID: profileID, downloadsDirectory: URL(fileURLWithPath: "/tmp"))
    #expect(namedItem.filename == "Custom Name.pdf")

    let res = FileViewerResolution(
      url: url, engine: .chromium, byteCount: 123, isCSVTruncatedPreview: false,
      isOfficeOrIWork: false, defaultAppName: "Preview")

    let idle = FileViewerPaneState.idle
    #expect(idle.item == nil)
    #expect(idle.resolution == nil)

    let loading = FileViewerPaneState.loading(item)
    #expect(loading.item == item)
    #expect(loading.resolution == nil)

    let chromium = FileViewerPaneState.chromium(item: item, tabID: UUID(), resolution: res)
    #expect(chromium.item == item)
    #expect(chromium.resolution == res)

    let quickLook = FileViewerPaneState.quickLook(item: item, resolution: res)
    #expect(quickLook.item == item)
    #expect(quickLook.resolution == res)

    let plainText = FileViewerPaneState.plainText(item: item, text: "<ok/>", resolution: res)
    #expect(plainText.item == item)
    #expect(plainText.resolution == res)

    let message = FileViewerPaneState.message(item: item, resolution: res)
    #expect(message.item == item)
    #expect(message.resolution == res)

    let crashed = FileViewerPaneState.crashed(
      item: item, resolution: res, status: "crashed", exitCode: 11)
    #expect(crashed.item == item)
    #expect(crashed.resolution == res)

    // Layout width calculations.
    #expect(
      FileViewerPaneLayout.paneWidth(
        windowWidth: 640, leadingWidth: 260, trailingWidth: 0, preferredWidth: 512) == 0)
    #expect(
      FileViewerPaneLayout.paneWidth(
        windowWidth: 1600, leadingWidth: 260, trailingWidth: 0, preferredWidth: 120)
        == FileViewerPaneLayout.minWidth)
    #expect(
      FileViewerPaneLayout.paneWidth(
        windowWidth: 2400, leadingWidth: 260, trailingWidth: 0, preferredWidth: 1400)
        == FileViewerPaneLayout.maxWidth)
    #expect(
      FileViewerPaneLayout.paneWidth(
        windowWidth: 1000, leadingWidth: 200, trailingWidth: 0, preferredWidth: 600) == 480)
    #expect(
      FileViewerPaneLayout.paneWidth(
        windowWidth: 1000, leadingWidth: 200, trailingWidth: 350, preferredWidth: 512) == 0)
  }

  // MARK: - 3. Controller Navigation, Narrow Window & Error Fallbacks

  @Test func controllerNavigationStepRetryAndOpenActions() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let fileA = try makeFile(in: dir, name: "a.txt", data: Data("alpha".utf8))
    let fileB = try makeFile(in: dir, name: "b.txt", data: Data("beta".utf8))
    let fileC = try makeFile(in: dir, name: "c.xml", data: Data("<c/>".utf8))

    // Detached controller (no engine) safely ignores open and actions.
    let detached = FileViewerPaneController()
    let detachedItem = FileViewerItem(id: "d", url: fileA, profileID: UUID())
    detached.open(detachedItem, in: [detachedItem])
    #expect(!detached.isOpen)
    #expect(!detached.step(1))
    detached.retryCurrentFile()
    detached.showCurrentInFinder()
    detached.openCurrentInDefaultApp()
    #expect(detached.openCurrentAsTab() == nil)
    detached.updateItems([detachedItem])

    let (store, engine, _) = try makeFixture()
    defer {
      _ = store
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }
    let pane = engine.fileViewerPane
    let profileID = store.session.selectedSpace.profileID
    var openedApps: [URL] = []
    var revealedURLs: [URL] = []
    pane.openInDefaultAppHandler = { url in
      openedApps.append(url)
      return true
    }
    pane.revealInFinderHandler = { url in
      revealedURLs.append(url)
    }

    let itemA = FileViewerItem(id: "a", url: fileA, profileID: profileID, downloadsDirectory: dir)
    let itemB = FileViewerItem(id: "b", url: fileB, profileID: profileID, downloadsDirectory: dir)
    let itemC = FileViewerItem(id: "c", url: fileC, profileID: profileID, downloadsDirectory: dir)

    // Empty list defaults to [itemA].
    pane.open(itemA, in: [])
    #expect(pane.isOpen)
    #expect(pane.items == [itemA])
    #expect(!pane.canGoPrevious)
    #expect(!pane.canGoNext)

    // Item not present in list defaults to index 0.
    pane.open(itemA, in: [itemB, itemC])
    #expect(pane.currentIndex == 0)
    #expect(pane.currentItem == itemB)

    // Multi-item navigation with step(-1) and step(+1).
    pane.open(itemA, in: [itemA, itemB, itemC])
    #expect(
      await waitUntil {
        if case .chromium(let current, _, _) = pane.state { return current == itemA }
        return false
      })
    #expect(!pane.canGoPrevious)
    #expect(pane.canGoNext)
    #expect(!pane.step(-1))

    #expect(pane.step(1))
    #expect(pane.currentItem == itemB)
    #expect(pane.canGoPrevious)
    #expect(pane.canGoNext)

    #expect(pane.step(1))
    #expect(pane.currentItem == itemC)
    #expect(
      await waitUntil {
        if case .plainText(let current, let text, _) = pane.state {
          return current == itemC && text == "<c/>"
        }
        return false
      })
    #expect(!pane.canGoNext)
    #expect(!pane.step(1))

    // showCurrentInFinder & openCurrentInDefaultApp.
    pane.showCurrentInFinder()
    pane.openCurrentInDefaultApp()
    #expect(revealedURLs == [fileC])
    #expect(openedApps == [fileC])

    // updateItems keeps pane open and updates currentIndex when item moves.
    pane.updateItems([itemC, itemA])
    #expect(pane.isOpen)
    #expect(pane.currentIndex == 0)
    #expect(pane.currentItem == itemC)

    // updateItems closes pane when current item drops out.
    pane.updateItems([itemA, itemB])
    #expect(!pane.isOpen)
    #expect(pane.state == .idle)

    // Retry after crash recovers preview.
    pane.open(itemA, in: [itemA])
    #expect(await waitUntil { pane.activePreviewTabID != nil })
    let tabID = try #require(pane.activePreviewTabID)
    #expect(pane.handleRendererGone(tabID: tabID, status: "killed", exitCode: 9))
    if case .crashed(_, _, let status, let code) = pane.state {
      #expect(status == "killed")
      #expect(code == 9)
    } else {
      Issue.record("Expected crashed state")
    }
    pane.retryCurrentFile()
    #expect(
      await waitUntil {
        if case .chromium = pane.state { return true }
        return false
      })
  }

  @Test func narrowWindowSingleClickRoutesTabDefaultAppAndFinderSafely() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let pdf = try makeFile(in: dir, name: "doc.pdf", data: Data("%PDF-1.4".utf8))
    let docx = try makeFile(in: dir, name: "report.docx", data: Data("pk".utf8))
    let script = try makeFile(in: dir, name: "run.sh", data: Data("#!/bin/sh\n".utf8))

    let (store, engine, _) = try makeFixture()
    defer {
      _ = store
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }
    let pane = engine.fileViewerPane
    let profileID = store.session.selectedSpace.profileID
    var openedApps: [URL] = []
    var revealedURLs: [URL] = []
    pane.openInDefaultAppHandler = {
      openedApps.append($0)
      return true
    }
    pane.revealInFinderHandler = { revealedURLs.append($0) }

    // Open pane while wide, then narrow window without closing via updateHostVisibility(canFit: false, isVisible: true).
    let pdfItem = FileViewerItem(id: "pdf", url: pdf, profileID: profileID, downloadsDirectory: dir)
    pane.open(pdfItem, in: [pdfItem])
    #expect(pane.isOpen)
    pane.updateHostVisibility(canFit: false, isVisible: true)
    #expect(!pane.canFitInWindow)

    // Non-file URL ignored in narrow mode, still closes open pane.
    let remoteItem = FileViewerItem(
      id: "web", url: URL(string: "https://example.com/a.pdf")!, profileID: profileID)
    pane.open(remoteItem, in: [remoteItem])
    #expect(!pane.isOpen)

    let tabsBefore = store.session.selectedSpace.tabs.count
    pane.open(pdfItem, in: [pdfItem])
    #expect(store.session.selectedSpace.tabs.count == tabsBefore + 1)

    let docxItem = FileViewerItem(id: "docx", url: docx, profileID: profileID)
    pane.open(docxItem, in: [docxItem])
    #expect(openedApps == [docx])

    let scriptItem = FileViewerItem(id: "sh", url: script, profileID: profileID)
    pane.open(scriptItem, in: [scriptItem])
    #expect(revealedURLs == [script])
    #expect(openedApps.count == 1)
  }

  @Test func plainTextUnreadableFallbackAndChromiumOpenFailureFallback() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let (store, engine, runtime) = try makeFixture()
    let pane = engine.fileViewerPane
    let profileID = store.session.selectedSpace.profileID

    // PlainText resolution pointing at a non-existent file -> readPlainText returns nil -> .message(.unreadable).
    let vanishedXML = dir.appending(path: "vanished.xml")
    pane.resolver = { url in
      FileViewerResolution(
        url: url, engine: .plainText, byteCount: 10, isCSVTruncatedPreview: false,
        isOfficeOrIWork: false, defaultAppName: nil)
    }
    let vanishedItem = FileViewerItem(id: "vanished", url: vanishedXML, profileID: profileID)
    pane.open(vanishedItem, in: [vanishedItem])
    #expect(
      await waitUntil {
        if case .message(_, let res) = pane.state { return res.engine == .message(.unreadable) }
        return false
      })

    // Chromium openFileTabID throwing -> transitions to .message(.unreadable) and cleans up router.
    let txtFile = try makeFile(in: dir, name: "note.txt", data: Data("hello".utf8))
    pane.resolver = { url in
      FileViewerResolution(
        url: url, engine: .chromium, byteCount: 5, isCSVTruncatedPreview: false,
        isOfficeOrIWork: false, defaultAppName: nil)
    }
    runtime.openFileTabError = NSError(domain: "test", code: 42)
    let txtItem = FileViewerItem(id: "txt", url: txtFile, profileID: profileID)
    pane.open(txtItem, in: [txtItem])
    #expect(
      await waitUntil {
        if case .message(_, let res) = pane.state { return res.engine == .message(.unreadable) }
        return false
      })
    #expect(pane.activePreviewTabID == nil)

    // Succeeding Chromium open exposes runtime view via chromiumPreviewView(for:).
    runtime.openFileTabError = nil
    let expectedView = NSView()
    pane.open(txtItem, in: [txtItem])
    #expect(await waitUntil { pane.activePreviewTabID != nil })
    let tabID = try #require(pane.activePreviewTabID)
    runtime.views[tabID.uuidString] = expectedView
    #expect(pane.chromiumPreviewView(for: tabID) === expectedView)
    #expect(pane.chromiumPreviewView(for: UUID()) == nil)
    pane.close()
    #expect(pane.chromiumPreviewView(for: tabID) == nil)
  }

  @Test func securityScopeAcquisitionBookmarkResolutionAndDeinitCleanup() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let downloadsDir = dir.appending(path: "Downloads")
    let outsideDir = dir.appending(path: "Outside")
    try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

    let insideFile = try makeFile(in: downloadsDir, name: "in.txt", data: Data("in".utf8))
    let outsideFile = try makeFile(in: outsideDir, name: "out.txt", data: Data("out".utf8))
    let resolvedFile = try makeFile(in: outsideDir, name: "resolved.txt", data: Data("res".utf8))

    final class ScopeTracker: @unchecked Sendable {
      var started: [URL] = []
      var stopped: [URL] = []
    }
    let tracker = ScopeTracker()
    let bookmarking = FileBookmarking(
      make: { _ in Data("bm".utf8) },
      resolve: { data in
        if data == Data("valid".utf8) {
          return ResolvedFileBookmark(url: resolvedFile, isStale: false)
        }
        return nil
      },
      startAccess: { url in
        tracker.started.append(url)
        return true
      },
      stopAccess: { url in
        tracker.stopped.append(url)
      })

    let (store, engine, _) = try makeFixture()
    let profileID = store.session.selectedSpace.profileID

    do {
      let controller = FileViewerPaneController(engine: engine, bookmarking: bookmarking)
      // Inside Downloads -> no security scope acquired.
      let insideItem = FileViewerItem(
        id: "in", url: insideFile, profileID: profileID, downloadsDirectory: downloadsDir)
      controller.open(insideItem, in: [insideItem])
      #expect(controller.heldSecurityScopeCount == 0)
      #expect(tracker.started.isEmpty)

      // Outside Downloads with valid bookmark -> resolves bookmark URL and acquires scope.
      let bookmarkedItem = FileViewerItem(
        id: "bm", url: outsideFile, profileID: profileID, downloadsDirectory: downloadsDir,
        securityScopedBookmark: Data("valid".utf8))
      controller.open(bookmarkedItem, in: [bookmarkedItem])
      #expect(controller.heldSecurityScopeCount == 1)
      #expect(tracker.started.last == resolvedFile)

      // Outside Downloads with invalid bookmark -> falls back to item.url; releases previous scope.
      let fallbackItem = FileViewerItem(
        id: "fb", url: outsideFile, profileID: profileID, downloadsDirectory: downloadsDir,
        securityScopedBookmark: Data("invalid".utf8))
      controller.open(fallbackItem, in: [fallbackItem])
      #expect(controller.heldSecurityScopeCount == 1)
      #expect(tracker.stopped == [resolvedFile])
      #expect(tracker.started.last == outsideFile)
      // Let controller deinit while holding scope -> deinit releases remaining scope.
    }

    #expect(tracker.stopped.contains(outsideFile))
  }

  // MARK: - 4. All BrowserEngine Runtime Event Routing & Teardown

  @Test func allRuntimeCallbacksRoutePreviewTabEventsAndLeaveNormalTabsAlone() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let pdf = try makeFile(in: dir, name: "doc.pdf", data: Data("%PDF-1.4".utf8))
    let pdfLink = dir.appending(path: "doc-link.pdf")
    try FileManager.default.createSymbolicLink(at: pdfLink, withDestinationURL: pdf)

    let (store, engine, runtime) = try makeFixture()
    defer {
      _ = store
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }
    let pane = engine.fileViewerPane
    let profileID = store.session.selectedSpace.profileID
    _ = store.openTab(
      URL(string: "https://example.com")!, in: store.session.selectedSpaceID, isSelected: true)
    let normalTab = try #require(store.session.selectedPage?.tab)
    engine.liveTabs.insert(normalTab.id)
    runtime.tabOwners[normalTab.id.uuidString] = (engine.windowID, profileID.uuidString)

    let item = FileViewerItem(id: "pdf", url: pdf, profileID: profileID, downloadsDirectory: dir)
    pane.open(item, in: [item])
    #expect(await waitUntil { pane.activePreviewTabID != nil })
    let previewID = try #require(pane.activePreviewTabID)
    let previewIDStr = previewID.uuidString
    let otherID = UUID()
    let otherPayload: [String: Any] = ["id": "other-req", "tabID": otherID.uuidString]

    // Non-matching tab ID returns false across all handlers.
    #expect(!pane.isPreviewTab(otherID))
    #expect(pane.isPreviewTab(previewID))
    #expect(!pane.isPreviewOpener(nil))
    #expect(!pane.isPreviewOpener(otherID))
    #expect(pane.isPreviewOpener(previewID))
    #expect(!pane.handleJavaScriptDialogRequest(otherPayload))
    #expect(!pane.handleWebsitePermissionRequest(otherPayload))
    #expect(!pane.handleDesktopCaptureRequest(otherPayload))
    #expect(!pane.handleDeviceChooserEvent(otherPayload))
    #expect(!pane.handleExternalAppRequest(otherPayload))
    #expect(!pane.handleHTTPAuthRequest(otherPayload))
    #expect(!pane.handleSavePromptRequest(otherPayload))
    #expect(!pane.handleWebShareRequest(otherPayload))
    #expect(!pane.handlePrintRequest(otherPayload))
    #expect(!pane.handleTabFullscreenChanged(tabID: otherID, active: true))
    #expect(!pane.handlePictureInPictureChanged(tabID: otherID, active: true))
    #expect(!pane.handleRendererGone(tabID: otherID, status: "crashed", exitCode: 1))
    #expect(!pane.handleTabAddressChanged(tabID: otherID, address: "https://example.com"))
    #expect(!pane.handleTabClosed(tabID: otherID))
    #expect(!pane.handleTabActivated(tabID: otherID))
    #expect(!pane.handleJavaScriptDialogRequest(["id": "missing-tab"]))

    // Fire EVERY runtime callback through BrowserEngine for previewTabID.
    runtime.onDesktopCaptureRequest?(["id": "dc-1", "tabID": previewIDStr])
    #expect(runtime.resolvedDesktopCaptures["dc-1"] == .some(nil))

    runtime.onWebShareRequest?(["id": "ws-1", "tabID": previewIDStr])
    #expect(runtime.resolvedWebShares["ws-1"] == WebShareOutcome.cancelled.rawValue)

    runtime.onPrintRequest?(["id": "pr-1", "tabID": previewIDStr])
    #expect(runtime.resolvedPrints["pr-1"] == false)

    runtime.onJavaScriptDialogRequest?([
      "id": "js-1", "tabID": previewIDStr, "type": "alert", "message": "hi",
    ])
    #expect(runtime.resolvedDialogs["js-1"] != nil)

    runtime.onWebsiteMediaRequest?([
      "id": "wm-1", "tabID": previewIDStr, "windowID": engine.windowID,
    ])
    #expect(runtime.resolvedMediaDecisions["wm-1"] == WebsitePermissionDecision.dismiss.rawValue)

    runtime.onSavePromptRequest?(["id": "sp-1", "tabID": previewIDStr])
    #expect(runtime.resolvedSavePrompts["sp-1"] == SavePromptRequest.Decision.ignore.rawValue)

    runtime.onDeviceChooserEvent?([
      "id": "dev-1", "kind": "deviceChooserRequested", "tabID": previewIDStr,
      "windowID": engine.windowID,
    ])
    #expect(runtime.resolvedDeviceChoosers["dev-1"] == .some(nil))

    runtime.onHTTPAuthRequest?(["id": "auth-1", "tabID": previewIDStr])
    #expect(runtime.rejectedHTTPAuths.contains("auth-1"))

    runtime.onExternalAppRequest?(["id": "ext-1", "tabID": previewIDStr])
    #expect(runtime.resolvedExternalApps["ext-1"] == false)

    // PiP and fullscreen changes + exitPreviewFullscreen.
    runtime.onPictureInPictureChanged?(previewIDStr, true)
    #expect(pane.isPictureInPictureActive)
    runtime.onTabFullscreenChanged?(previewIDStr, true)
    #expect(pane.isPreviewFullscreen)

    pane.exitPreviewFullscreen()
    #expect(!pane.isPreviewFullscreen)
    #expect(runtime.exitedFullscreenTabIDs.contains(previewIDStr))
    // Calling exitPreviewFullscreen when not fullscreen is a safe no-op.
    pane.exitPreviewFullscreen()

    // onTabActivated restores normal selected tab and bumps focusRequestCount.
    let focusBefore = pane.focusRequestCount
    runtime.onTabActivated?(previewIDStr, profileID.uuidString)
    #expect(pane.focusRequestCount == focusBefore &+ 1)
    #expect(runtime.activatedTabIDs.contains(normalTab.id.uuidString))

    // onTabOpened from preview tab strips preview openerID and opens normal tab.
    let childTabID = UUID()
    let tabsBeforeOpen = store.session.selectedSpace.tabs.count
    runtime.tabOwners[childTabID.uuidString] = (engine.windowID, profileID.uuidString)
    runtime.onNewTab?(
      childTabID.uuidString, profileID.uuidString,
      "https://example.com/from-preview", previewIDStr, true)
    #expect(store.session.selectedSpace.tabs.count == tabsBeforeOpen + 1)

    // onTabChanged: whitespace, about:blank, same file URL, symlink to same file -> stays open.
    runtime.onTabChanged?(previewIDStr, "   ", "", false, false, false)
    runtime.onTabChanged?(previewIDStr, "about:blank", "", false, false, false)
    runtime.onTabChanged?(previewIDStr, pdf.absoluteString, "", false, false, false)
    runtime.onTabChanged?(previewIDStr, pdfLink.absoluteString, "", false, false, false)
    #expect(pane.isOpen)

    // Re-activate PiP + fullscreen and test teardown via close().
    runtime.onPictureInPictureChanged?(previewIDStr, true)
    runtime.onTabFullscreenChanged?(previewIDStr, true)
    runtime.deferDiscardReleaseForTabID = previewIDStr
    pane.close()
    #expect(runtime.exitedPiPTabIDs.contains(previewIDStr))
    #expect(runtime.exitedFullscreenTabIDs.filter { $0 == previewIDStr }.count == 2)
    #expect(pane.closingPreviewTabIDs.contains(previewID))
    runtime.finishDeferredDiscardRelease(previewIDStr)
    #expect(!pane.closingPreviewTabIDs.contains(previewID))

    // Unexpected onTabClosed for active preview tab clears activePreviewTabID cleanly.
    pane.open(item, in: [item])
    #expect(await waitUntil { pane.activePreviewTabID != nil })
    let previewID2 = try #require(pane.activePreviewTabID)
    runtime.tabOwners.removeValue(forKey: previewID2.uuidString)
    runtime.onTabClosed?(previewID2.uuidString, engine.windowID)
    #expect(pane.activePreviewTabID == nil)

    // onWindowClosed tears down pane state cleanly.
    pane.open(item, in: [item])
    #expect(await waitUntil { pane.activePreviewTabID != nil })
    runtime.onWindowClosed?(engine.windowID, false)
    #expect(!pane.isOpen)
    #expect(pane.state == .idle)
    #expect(pane.activePreviewTabID == nil)
  }

  // MARK: - 5. BrowserStore, Find, ResponderContainment & canOpenCurrentAsTab

  @Test func storeLibraryDrawerFullscreenFindAndResponderContainmentIntegration() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let pdf = try makeFile(in: dir, name: "doc.pdf", data: Data("%PDF-1.4".utf8))
    let docx = try makeFile(in: dir, name: "doc.docx", data: Data("pk".utf8))
    let zip = try makeFile(in: dir, name: "doc.zip", data: Data("pk".utf8))
    let html = try makeFile(in: dir, name: "doc.html", data: Data("<p>hi</p>".utf8))
    let missing = dir.appending(path: "missing.pdf")

    let (store, engine, _) = try makeFixture()
    defer {
      _ = store
      engine.fileViewerPane.close()
      engine.suspensionTask?.cancel()
    }
    let pane = engine.fileViewerPane
    let profileID = store.session.selectedSpace.profileID

    // ResponderContainment edge cases.
    let container = NSView()
    let child = NSView()
    let outside = NSView()
    container.addSubview(child)
    #expect(!ResponderContainment.contains(nil, in: container))
    #expect(!ResponderContainment.contains(child, in: nil))
    #expect(ResponderContainment.contains(container, in: container))
    #expect(ResponderContainment.contains(child, in: container))
    #expect(!ResponderContainment.contains(outside, in: container))

    let fieldEditor = NSTextView()
    let insideDelegate = TextViewDelegateHostView()
    container.addSubview(insideDelegate)
    fieldEditor.delegate = insideDelegate
    #expect(ResponderContainment.contains(fieldEditor, in: container))

    let outsideDelegate = TextViewDelegateHostView()
    fieldEditor.delegate = outsideDelegate
    #expect(!ResponderContainment.contains(fieldEditor, in: container))

    let customResponder = NSResponder()
    customResponder.nextResponder = container
    #expect(ResponderContainment.contains(customResponder, in: container))

    let unrelatedResponder = NSResponder()
    #expect(!ResponderContainment.contains(unrelatedResponder, in: container))

    // Store.showPageFind() intercepts when pane has focus, does not when focus is outside.
    let pdfItem = FileViewerItem(id: "pdf", url: pdf, profileID: profileID, downloadsDirectory: dir)
    pane.open(pdfItem, in: [pdfItem])
    #expect(await waitUntil { pane.activePreviewTabID != nil })
    pane.hostView = container
    #expect(pane.handleFindShortcut(responder: child))
    #expect(pane.showFindUnavailableNotice)
    #expect(!pane.handleFindShortcut(responder: outside))

    // Store.showLibraryDrawer(.spaces), selectLibraryDrawerSection(.spaces), closeLibraryDrawer() close pane.
    store.showLibraryDrawer(.downloads)
    #expect(pane.isOpen)
    store.showLibraryDrawer(.spaces)
    #expect(!pane.isOpen)

    store.showLibraryDrawer(.downloads)
    pane.open(pdfItem, in: [pdfItem])
    #expect(pane.isOpen)
    store.selectLibraryDrawerSection(.spaces)
    #expect(!pane.isOpen)

    pane.open(pdfItem, in: [pdfItem])
    #expect(pane.isOpen)
    store.closeLibraryDrawer()
    #expect(!pane.isOpen)

    // HTML fullscreen closes pane.
    let tabID = try #require(
      store.openTab(
        URL(string: "https://example.com")!, in: store.session.selectedSpaceID, isSelected: true))
    pane.open(pdfItem, in: [pdfItem])
    #expect(pane.isOpen)
    store.receiveHTMLFullscreen(tabID, active: true)
    #expect(!pane.isOpen)
    store.receiveHTMLFullscreen(tabID, active: false)

    // canOpenCurrentAsTab across all resolution engines.
    let docxItem = FileViewerItem(id: "docx", url: docx, profileID: profileID)
    pane.open(docxItem, in: [docxItem])
    #expect(
      await waitUntil {
        if case .quickLook = pane.state { return true }
        return false
      })
    #expect(!pane.canOpenCurrentAsTab)

    let missingItem = FileViewerItem(id: "miss", url: missing, profileID: profileID)
    pane.open(missingItem, in: [missingItem])
    #expect(
      await waitUntil {
        if case .message(_, let r) = pane.state { return r.engine == .message(.missing) }
        return false
      })
    #expect(!pane.canOpenCurrentAsTab)

    let zipItem = FileViewerItem(id: "zip", url: zip, profileID: profileID)
    pane.open(zipItem, in: [zipItem])
    #expect(
      await waitUntil {
        if case .message(_, let r) = pane.state { return r.engine == .message(.unsupported) }
        return false
      })
    #expect(!pane.canOpenCurrentAsTab)

    let htmlItem = FileViewerItem(id: "html", url: html, profileID: profileID)
    pane.open(htmlItem, in: [htmlItem])
    #expect(
      await waitUntil {
        if case .message(_, let r) = pane.state { return r.engine == .message(.activeWebDocument) }
        return false
      })
    #expect(pane.canOpenCurrentAsTab)
    let openedTab = pane.openCurrentAsTab()
    #expect(openedTab != nil)
    #expect(!pane.isOpen)
  }
}

private final class FileViewerCoverageSpyRuntime: PageRuntimeStandIn {
  var openWindowIDs: Set<String> = []
  var views: [String: NSView] = [:]
  var openFileTabError: Error?
  var deferDiscardReleaseForTabID: String?
  var activatedTabIDs: [String] = []
  var exitedFullscreenTabIDs: [String] = []
  var exitedPiPTabIDs: [String] = []
  var resolvedDialogs: [String: Bool] = [:]
  var resolvedMediaDecisions: [String: String] = [:]
  var resolvedPrints: [String: Bool] = [:]
  var resolvedDesktopCaptures: [String: String?] = [:]
  var resolvedWebShares: [String: String] = [:]
  var resolvedDeviceChoosers: [String: String?] = [:]
  var resolvedExternalApps: [String: Bool] = [:]
  var rejectedHTTPAuths: Set<String> = []
  var resolvedSavePrompts: [String: String] = [:]

  override func isWindowOpenID(_ windowID: String) -> Bool { openWindowIDs.contains(windowID) }
  override func view(forTabID tabID: String) -> NSView? { views[tabID] }

  override func openTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    tabOwners[tabID] = (windowID, profileID)
  }

  override func openFileTabID(
    _ tabID: String, profileID: String, windowID: String, url: String
  ) throws {
    if let openFileTabError { throw openFileTabError }
    tabOwners[tabID] = (windowID, profileID)
  }

  override func activateTabID(_ tabID: String) {
    activatedTabIDs.append(tabID)
  }

  override func closeTabID(_ tabID: String) {
    if let owner = tabOwners.removeValue(forKey: tabID) {
      onTabClosed?(tabID, owner.windowID)
    }
  }

  override func discardTabID(_ tabID: String) {
    if deferDiscardReleaseForTabID == tabID { return }
    if let owner = tabOwners.removeValue(forKey: tabID) {
      onTabClosed?(tabID, owner.windowID)
    }
  }

  func finishDeferredDiscardRelease(_ tabID: String) {
    if deferDiscardReleaseForTabID == tabID { deferDiscardReleaseForTabID = nil }
    if let owner = tabOwners.removeValue(forKey: tabID) {
      onTabClosed?(tabID, owner.windowID)
    }
  }

  override func exitFullscreen(forTabID tabID: String, windowID: String, profileID: String) -> Bool
  {
    exitedFullscreenTabIDs.append(tabID)
    return true
  }

  override func exitPictureInPicture(inTabID tabID: String) {
    exitedPiPTabIDs.append(tabID)
  }

  override func resolveJavaScriptDialogRequestID(
    _ requestID: String, accepted: Bool, input: String?
  ) {
    resolvedDialogs[requestID] = accepted
  }

  override func resolveWebsitePermissionRequestID(
    _ requestID: String, decision: String, audioDeviceID: String?, videoDeviceID: String?
  ) {
    resolvedMediaDecisions[requestID] = decision
  }

  override func resolvePrintRequestID(_ requestID: String, accepted: Bool) {
    resolvedPrints[requestID] = accepted
  }

  override func resolveDesktopCaptureRequestID(_ requestID: String, sourceID: String?) {
    resolvedDesktopCaptures[requestID] = sourceID
  }

  override func resolveDesktopCaptureRequestID(
    _ requestID: String, sourceID: String?, sharesSound: Bool
  ) {
    resolvedDesktopCaptures[requestID] = sourceID
  }

  override func resolveWebShareRequestID(_ requestID: String, outcome: String) {
    resolvedWebShares[requestID] = outcome
  }

  override func resolveDeviceChooserRequestID(_ requestID: String, optionID: String?) {
    resolvedDeviceChoosers[requestID] = optionID
  }

  override func resolveExternalAppRequestID(_ requestID: String, accepted: Bool) {
    resolvedExternalApps[requestID] = accepted
  }

  override func resolveHTTPAuthRequestID(
    _ requestID: String, tabID: String, username: String?, password: String?
  ) {
    if username == nil && password == nil {
      rejectedHTTPAuths.insert(requestID)
    }
  }

  override func resolveSavePromptRequestID(_ requestID: String, decision: String) {
    resolvedSavePrompts[requestID] = decision
  }

  override func stopFinding(inTabID tabID: String) {}
}

private final class TextViewDelegateHostView: NSView, NSTextViewDelegate {}
