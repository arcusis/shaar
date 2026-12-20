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
      !LocalFileTabProbeEvaluation.matchesLoadedPDF(
        tabURL: pdfURL, requested: pdfURL, tabTitle: "Local PDF Proof",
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
  }

  @Test func verdictRequiresAllChecksZeroExitAndNoError() {
    #expect(
      LocalFileTabProbeEvaluation.passed(
        checks: ["htmlLoaded": true, "pdfLoaded": true], error: nil, exitCode: 0))
    #expect(
      !LocalFileTabProbeEvaluation.passed(
        checks: ["htmlLoaded": true, "pdfLoaded": false], error: nil, exitCode: 0))
    #expect(
      !LocalFileTabProbeEvaluation.passed(
        checks: ["htmlLoaded": true], error: "failed", exitCode: 0))
    #expect(
      !LocalFileTabProbeEvaluation.passed(
        checks: ["htmlLoaded": true], error: nil, exitCode: 1))
    #expect(!LocalFileTabProbeEvaluation.passed(checks: [:], error: nil, exitCode: 0))
  }
}
