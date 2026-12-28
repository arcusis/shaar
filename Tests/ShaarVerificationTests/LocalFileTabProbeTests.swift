// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ShaarVerification

@Suite @MainActor
struct LocalFileTabProbeTests {
  private var bundledExecutable: URL {
    URL(filePath: "/tmp/Shaar Verification.app/Contents/MacOS/ShaarVerification")
  }

  private var bundledFramework: String {
    "/tmp/Shaar Verification.app/Contents/Frameworks/Chromium Framework.framework"
  }

  @Test func configurationParsesBundledFrameworkAndFixtures() throws {
    let arguments = [
      "ShaarVerification", "--probe-local-file-tabs",
      "--probe-framework", bundledFramework,
      "--probe-output", "/tmp/local-file-probe/report.json",
      "--probe-data-dir", "/tmp/local-file-probe/data",
      "--probe-html", "/tmp/local-file-probe/local-proof.html",
      "--probe-pdf", "/tmp/local-file-probe/local-proof.pdf",
      "--probe-unicode-html", "/tmp/local-file-probe/שלום page.html",
    ]
    let config = try LocalFileTabProbeConfiguration.parse(
      arguments: arguments, executableURL: bundledExecutable)
    #expect(config.restoreTabID == nil)
    let id = UUID()
    let restore = try LocalFileTabProbeConfiguration.parse(
      arguments: arguments + ["--probe-restore-tab", id.uuidString],
      executableURL: bundledExecutable)
    #expect(restore.restoreTabID == id)
    #expect(throws: Error.self) {
      _ = try LocalFileTabProbeConfiguration.parse(
        arguments: arguments + ["--probe-restore-tab", "bad"], executableURL: bundledExecutable)
    }
    #expect(config.htmlURL.lastPathComponent == "local-proof.html")
    #expect(config.pdfURL.lastPathComponent == "local-proof.pdf")
    #expect(config.unicodeHTMLURL.lastPathComponent == "שלום page.html")
  }

  @Test func onlyTheInitialProcessAcceptsAnHTMLBookmarkOnStandardInput() throws {
    let files = FileManager.default
    let root = URL(filePath: "/private/tmp").appending(
      path: UUID().uuidString, directoryHint: .isDirectory)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let html = root.appending(path: "local-proof.html")
    let other = root.appending(path: "other.html")
    try Data().write(to: html)
    try Data().write(to: other)
    let bookmark = try html.bookmarkData()
    let arguments = [
      "--probe-framework", bundledFramework, "--probe-output",
      root.appending(path: "report.json").path,
      "--probe-data-dir", root.appending(path: "data").path, "--probe-html", html.path,
      "--probe-pdf", root.appending(path: "page.pdf").path,
      "--probe-unicode-html", root.appending(path: "שלום.html").path, "--probe-html-grant",
    ]

    func parse(_ input: Data, flags: [String] = ["-"]) throws -> LocalFileTabProbeConfiguration {
      let pipe = Pipe()
      try pipe.fileHandleForWriting.write(contentsOf: input)
      try pipe.fileHandleForWriting.close()
      return try LocalFileTabProbeConfiguration.parse(
        arguments: arguments + flags, executableURL: bundledExecutable,
        grantInput: pipe.fileHandleForReading)
    }

    let config = try parse(bookmark)
    #expect(
      config.htmlURL.resolvingSymlinksInPath().standardizedFileURL
        == html.resolvingSymlinksInPath().standardizedFileURL)
    for invalid in [Data(), Data("invalid".utf8), try other.bookmarkData()] {
      #expect(throws: LocalFileTabProbeConfiguration.Failure.self) { _ = try parse(invalid) }
    }
    #expect(throws: LocalFileTabProbeConfiguration.Failure.self) {
      _ = try parse(bookmark, flags: ["-", "--probe-restore-tab", UUID().uuidString])
    }
    // Even a valid bookmark outside the data directory must never be accepted by path.
    let grant = root.appending(path: "outside-grant")
    try bookmark.write(to: grant)
    #expect(throws: LocalFileTabProbeConfiguration.Failure.self) {
      _ = try parse(bookmark, flags: [grant.path])
    }
  }

  @Test func configurationRejectsUnbundledFrameworkAndMissingFlags() {
    let unbundled = [
      "ShaarVerification", "--probe-local-file-tabs",
      "--probe-framework", "/opt/elsewhere/Chromium Framework.framework",
      "--probe-output", "/tmp/report.json",
      "--probe-data-dir", "/tmp/data",
      "--probe-html", "/tmp/a.html",
      "--probe-pdf", "/tmp/a.pdf",
      "--probe-unicode-html", "/tmp/b.html",
    ]
    #expect(throws: Error.self) {
      _ = try LocalFileTabProbeConfiguration.parse(
        arguments: unbundled, executableURL: bundledExecutable)
    }

    let missingPDF = [
      "ShaarVerification", "--probe-local-file-tabs",
      "--probe-framework", bundledFramework,
      "--probe-output", "/tmp/report.json",
      "--probe-data-dir", "/tmp/data",
      "--probe-html", "/tmp/a.html",
      "--probe-unicode-html", "/tmp/b.html",
    ]
    #expect(throws: Error.self) {
      _ = try LocalFileTabProbeConfiguration.parse(
        arguments: missingPDF, executableURL: bundledExecutable)
    }

    let directoryFixture = [
      "ShaarVerification", "--probe-local-file-tabs",
      "--probe-framework", bundledFramework,
      "--probe-output", "/tmp/report.json",
      "--probe-data-dir", "/tmp/data",
      "--probe-html", "/tmp/dir/",
      "--probe-pdf", "/tmp/a.pdf",
      "--probe-unicode-html", "/tmp/b.html",
    ]
    do {
      _ = try LocalFileTabProbeConfiguration.parse(
        arguments: directoryFixture, executableURL: bundledExecutable)
      Issue.record("Directory fixture path must be rejected")
    } catch {
      #expect(error.localizedDescription.contains("Invalid local file fixture URL"))
    }
  }

  @Test func evaluationRequiresCleanLoadedHTMLAndRenderedTitle() {
    let htmlURL = URL(fileURLWithPath: "/tmp/local-proof.html")
    #expect(
      LocalFileTabProbeEvaluation.matchesLoadedDocument(
        tabURL: htmlURL, requested: htmlURL, title: "Local HTML Proof",
        documentTitle: "Local HTML Proof", expectedTitle: "Local HTML Proof",
        loading: false, notice: nil))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedDocument(
        tabURL: htmlURL, requested: htmlURL, title: "Local HTML Proof",
        documentTitle: "Local HTML Proof", expectedTitle: "Local HTML Proof",
        loading: false, notice: "This tab could not be opened. Try reloading it."))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedDocument(
        tabURL: htmlURL, requested: htmlURL, title: "Local HTML Proof",
        documentTitle: "", expectedTitle: "Local HTML Proof",
        loading: false, notice: nil))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedDocument(
        tabURL: htmlURL, requested: htmlURL, title: "Local HTML Proof",
        documentTitle: "Local HTML Proof", expectedTitle: "Local HTML Proof",
        loading: true, notice: nil))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedDocument(
        tabURL: nil, requested: htmlURL, title: "Local HTML Proof",
        documentTitle: "Local HTML Proof", expectedTitle: "Local HTML Proof",
        loading: false, notice: nil))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedDocument(
        tabURL: URL(fileURLWithPath: "/tmp/other.html"), requested: htmlURL,
        title: "Local HTML Proof", documentTitle: "Local HTML Proof",
        expectedTitle: "Local HTML Proof", loading: false, notice: nil))
  }

  @Test func evaluationChecksPDFViewerContentTypeEmbedTitleAndZeroDownloads() {
    let pdfURL = URL(fileURLWithPath: "/tmp/local-proof.pdf")
    #expect(
      LocalFileTabProbeEvaluation.matchesLoadedPDF(
        tabURL: pdfURL, requested: pdfURL, tabTitle: "Local PDF Proof",
        contentType: "application/pdf", hasEmbed: true, loading: false, notice: nil,
        downloadCount: 0))
    #expect(
      LocalFileTabProbeEvaluation.matchesLoadedPDF(
        tabURL: pdfURL, requested: pdfURL, tabTitle: "local-proof.pdf",
        contentType: "application/pdf", hasEmbed: true, loading: false, notice: nil,
        downloadCount: 0))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedPDF(
        tabURL: pdfURL, requested: pdfURL, tabTitle: "Local PDF Proof",
        contentType: "text/html", hasEmbed: true, loading: false, notice: nil,
        downloadCount: 0))
    #expect(
      LocalFileTabProbeEvaluation.matchesLoadedPDF(
        tabURL: pdfURL, requested: pdfURL, tabTitle: "Local PDF Proof",
        contentType: "application/pdf", hasEmbed: false, loading: false, notice: nil,
        downloadCount: 0))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedPDF(
        tabURL: pdfURL, requested: pdfURL, tabTitle: "local-proof.pdf",
        contentType: "application/pdf", hasEmbed: false, loading: false, notice: nil,
        downloadCount: 0))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedPDF(
        tabURL: pdfURL, requested: pdfURL, tabTitle: "Local PDF Proof",
        contentType: "application/pdf", hasEmbed: true, loading: false, notice: nil,
        downloadCount: 1))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedPDF(
        tabURL: pdfURL, requested: pdfURL, tabTitle: "Local PDF Proof",
        contentType: "application/pdf", hasEmbed: true, loading: false,
        notice: "This tab could not be opened. Try reloading it.", downloadCount: 0))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedPDF(
        tabURL: nil, requested: pdfURL, tabTitle: "Local PDF Proof",
        contentType: "application/pdf", hasEmbed: true, loading: false, notice: nil,
        downloadCount: 0))
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedPDF(
        tabURL: URL(fileURLWithPath: "/tmp/other.pdf"), requested: pdfURL,
        tabTitle: "Local PDF Proof", contentType: "application/pdf", hasEmbed: true,
        loading: false, notice: nil, downloadCount: 0))
  }

  @Test func verdictRequiresAllChecksZeroExitAndNoError() {
    let required = LocalFileTabProbeEvaluation.initialChecks
    let allPassed = Dictionary(
      uniqueKeysWithValues: required.map { ($0, true) })
    #expect(LocalFileTabProbeEvaluation.failedChecks(checks: allPassed, required: required).isEmpty)
    #expect(LocalFileTabProbeEvaluation.notRunChecks(checks: allPassed, required: required).isEmpty)
    #expect(
      LocalFileTabProbeEvaluation.passed(
        checks: allPassed, required: required, error: nil, exitCode: 0))

    var oneFailed = allPassed
    oneFailed["pdfLoaded"] = false
    #expect(
      LocalFileTabProbeEvaluation.failedChecks(checks: oneFailed, required: required) == [
        "pdfLoaded"
      ])
    #expect(LocalFileTabProbeEvaluation.notRunChecks(checks: oneFailed, required: required).isEmpty)
    #expect(
      !LocalFileTabProbeEvaluation.passed(
        checks: oneFailed, required: required, error: nil, exitCode: 0))

    var oneNotRun = allPassed
    oneNotRun.removeValue(forKey: "sleepWakeLoaded")
    oneNotRun["pdfLoaded"] = false
    #expect(
      LocalFileTabProbeEvaluation.failedChecks(checks: oneNotRun, required: required) == [
        "pdfLoaded"
      ])
    #expect(
      LocalFileTabProbeEvaluation.notRunChecks(checks: oneNotRun, required: required) == [
        "sleepWakeLoaded"
      ])
    #expect(
      !LocalFileTabProbeEvaluation.passed(
        checks: oneNotRun, required: required, error: nil, exitCode: 0))

    #expect(
      !LocalFileTabProbeEvaluation.passed(
        checks: allPassed, required: required, error: "failed", exitCode: 0))
    #expect(
      !LocalFileTabProbeEvaluation.passed(
        checks: allPassed, required: required, error: nil, exitCode: 1))
    #expect(
      !LocalFileTabProbeEvaluation.passed(checks: [:], required: required, error: nil, exitCode: 0))
  }

  @Test func savedTabMatchesTheCanonicalFixtureThroughASymlink() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "file.html")
    let link = root.appending(path: "alias.html")
    try Data("fixture".utf8).write(to: file)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    let tab = BrowserTab(url: link, fileBookmark: Data([1]))
    #expect(LocalFileTabProbeEvaluation.matchesSavedTab(tab, id: tab.id, requested: file))
  }

  @Test func coldRestoreRequiresSavedIdentityBookmarkAndEveryRendererCheck() {
    let file = URL(filePath: "/tmp/page.html")
    let tab = BrowserTab(url: file, fileBookmark: Data([1]))
    #expect(LocalFileTabProbeEvaluation.matchesSavedTab(tab, id: tab.id, requested: file))
    #expect(!LocalFileTabProbeEvaluation.matchesSavedTab(tab, id: UUID(), requested: file))
    #expect(
      !LocalFileTabProbeEvaluation.matchesSavedTab(
        tab, id: tab.id, requested: URL(filePath: "/tmp/other.html")))
    for data in [nil, Data()] {
      let missing = BrowserTab(url: file, fileBookmark: data)
      #expect(
        !LocalFileTabProbeEvaluation.matchesSavedTab(missing, id: missing.id, requested: file))
    }
    let required = LocalFileTabProbeEvaluation.restoreChecks
    let checks = Dictionary(uniqueKeysWithValues: required.map { ($0, true) })
    #expect(
      LocalFileTabProbeEvaluation.passed(
        checks: checks, required: required, error: nil, exitCode: 0))
    for key in required {
      var incomplete = checks
      incomplete[key] = nil
      #expect(
        !LocalFileTabProbeEvaluation.passed(
          checks: incomplete, required: required, error: nil, exitCode: 0))
    }
    #expect(
      !LocalFileTabProbeEvaluation.matchesLoadedDocument(
        tabURL: file, requested: file, title: LocalFileTabProbeEvaluation.restoredHTMLTitle,
        documentTitle: LocalFileTabProbeEvaluation.expectedHTMLTitle,
        expectedTitle: LocalFileTabProbeEvaluation.restoredHTMLTitle, loading: false, notice: nil))
  }
}
