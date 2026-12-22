// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
    #expect(config.htmlURL.lastPathComponent == "local-proof.html")
    #expect(config.pdfURL.lastPathComponent == "local-proof.pdf")
    #expect(config.unicodeHTMLURL.lastPathComponent == "שלום page.html")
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
    let allPassed = Dictionary(
      uniqueKeysWithValues: LocalFileTabProbeEvaluation.allCheckNames.map { ($0, true) })
    #expect(LocalFileTabProbeEvaluation.failedChecks(checks: allPassed).isEmpty)
    #expect(LocalFileTabProbeEvaluation.notRunChecks(checks: allPassed).isEmpty)
    #expect(LocalFileTabProbeEvaluation.passed(checks: allPassed, error: nil, exitCode: 0))

    var oneFailed = allPassed
    oneFailed["pdfLoaded"] = false
    #expect(LocalFileTabProbeEvaluation.failedChecks(checks: oneFailed) == ["pdfLoaded"])
    #expect(LocalFileTabProbeEvaluation.notRunChecks(checks: oneFailed).isEmpty)
    #expect(!LocalFileTabProbeEvaluation.passed(checks: oneFailed, error: nil, exitCode: 0))

    var oneNotRun = allPassed
    oneNotRun.removeValue(forKey: "sleepWakeLoaded")
    oneNotRun["pdfLoaded"] = false
    #expect(LocalFileTabProbeEvaluation.failedChecks(checks: oneNotRun) == ["pdfLoaded"])
    #expect(LocalFileTabProbeEvaluation.notRunChecks(checks: oneNotRun) == ["sleepWakeLoaded"])
    #expect(!LocalFileTabProbeEvaluation.passed(checks: oneNotRun, error: nil, exitCode: 0))

    #expect(!LocalFileTabProbeEvaluation.passed(checks: allPassed, error: "failed", exitCode: 0))
    #expect(!LocalFileTabProbeEvaluation.passed(checks: allPassed, error: nil, exitCode: 1))
    #expect(!LocalFileTabProbeEvaluation.passed(checks: [:], error: nil, exitCode: 0))
  }
}
