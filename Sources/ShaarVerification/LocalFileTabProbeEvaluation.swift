// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

struct LocalFileTabProbeConfiguration: Equatable {
  let frameworkURL: URL
  let outputURL: URL
  let dataRoot: URL
  let htmlURL: URL
  let pdfURL: URL
  let unicodeHTMLURL: URL

  @MainActor
  static func parse(
    arguments: [String], executableURL: URL?
  ) throws -> LocalFileTabProbeConfiguration {
    func value(after flag: String) throws -> String {
      guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1)
      else { throw Failure("Missing \(flag).") }
      return arguments[index + 1]
    }
    let framework = URL(filePath: try value(after: "--probe-framework"))
    guard let executableURL,
      ShaarFirstTabProbe.isBundledFramework(framework, for: executableURL)
    else { throw Failure("The probe requires Shaar Verification.app and its bundled engine.") }
    func fixtureURL(after flag: String) throws -> URL {
      let rawURL = URL(filePath: try value(after: flag))
      let resolved = rawURL.resolvingSymlinksInPath().standardizedFileURL
      guard NavigationInput.isLocalFileURL(rawURL), NavigationInput.isLocalFileURL(resolved) else {
        throw Failure("Invalid local file fixture URL: \(rawURL.absoluteString)")
      }
      return resolved
    }
    let htmlURL = try fixtureURL(after: "--probe-html")
    let pdfURL = try fixtureURL(after: "--probe-pdf")
    let unicodeHTMLURL = try fixtureURL(after: "--probe-unicode-html")
    return LocalFileTabProbeConfiguration(
      frameworkURL: framework,
      outputURL: URL(filePath: try value(after: "--probe-output")),
      dataRoot: URL(filePath: try value(after: "--probe-data-dir"), directoryHint: .isDirectory),
      htmlURL: htmlURL,
      pdfURL: pdfURL,
      unicodeHTMLURL: unicodeHTMLURL)
  }

  struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}

enum LocalFileTabProbeEvaluation {
  static let expectedHTMLTitle = "Local HTML Proof"
  static let expectedUnicodeTitle = "Hebrew Space Proof"
  static let expectedPDFMetadataTitle = "Local PDF Proof"
  static let allCheckNames: [String] = [
    "supportsOpenFileTab",
    "htmlLoaded",
    "htmlReloaded",
    "pdfLoaded",
    "pdfReloaded",
    "unicodeLoaded",
    "duplicateLoaded",
    "reopenClosedLoaded",
    "sleepWakeLoaded",
    "privateWindowRejectedFile",
    "windowsHidden",
  ]

  static func matchesLoadedDocument(
    tabURL: URL?, requested: URL, title: String?, documentTitle: String?,
    expectedTitle: String, loading: Bool?, notice: String?
  ) -> Bool {
    guard let tabURL,
      tabURL.resolvingSymlinksInPath().standardizedFileURL
        == requested.resolvingSymlinksInPath().standardizedFileURL
    else {
      return false
    }
    return loading == false && notice == nil && title == expectedTitle
      && documentTitle == expectedTitle
  }

  /// Chromium 157's OOPIF PDF viewer leaves `document.title` empty on the host frame and places
  /// its `<embed>` inside a closed shadow root, so `document.querySelector('embed')` returns
  /// `false` on the host document. PDF readiness accepts either a visible `<embed>` with a matching
  /// title (metadata title or filename) or the parsed PDF metadata title (`WebContents::GetTitle`)
  /// alongside `application/pdf`, load completion, no failure notice, and zero downloads.
  static func matchesLoadedPDF(
    tabURL: URL?, requested: URL, tabTitle: String?, contentType: String?, hasEmbed: Bool,
    loading: Bool?, notice: String?, downloadCount: Int
  ) -> Bool {
    guard let tabURL,
      tabURL.resolvingSymlinksInPath().standardizedFileURL
        == requested.resolvingSymlinksInPath().standardizedFileURL
    else {
      return false
    }
    let cleanTitle = (tabTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let titleMatches =
      cleanTitle == expectedPDFMetadataTitle || cleanTitle == requested.lastPathComponent
    let rendered = (hasEmbed && titleMatches) || cleanTitle == expectedPDFMetadataTitle
    return loading == false && notice == nil && downloadCount == 0 && rendered
      && contentType == "application/pdf"
  }

  static func failedChecks(checks: [String: Bool]) -> [String] {
    allCheckNames.filter { checks[$0] == false }
  }

  static func notRunChecks(checks: [String: Bool]) -> [String] {
    allCheckNames.filter { checks[$0] == nil }
  }

  static func passed(checks: [String: Bool], error: String?, exitCode: Int32) -> Bool {
    error == nil && exitCode == 0 && allCheckNames.allSatisfy { checks[$0] == true }
  }
}
