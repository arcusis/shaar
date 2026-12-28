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
  let restoreTabID: UUID?

  @MainActor
  static func parse(
    arguments: [String], executableURL: URL?, grantInput: FileHandle = .standardInput
  ) throws -> LocalFileTabProbeConfiguration {
    let framework = URL(filePath: try arguments.requiredValue(after: "--probe-framework"))
    guard let executableURL,
      ShaarFirstTabProbe.isBundledFramework(framework, for: executableURL)
    else { throw Failure("The probe requires Shaar Verification.app and its bundled engine.") }
    func fixtureURL(after flag: String) throws -> URL {
      let rawURL = URL(filePath: try arguments.requiredValue(after: flag))
      let resolved = rawURL.resolvingSymlinksInPath().standardizedFileURL
      guard NavigationInput.isLocalFileURL(rawURL), NavigationInput.isLocalFileURL(resolved) else {
        throw Failure("Invalid local file fixture URL: \(rawURL.absoluteString)")
      }
      return resolved
    }
    var htmlURL = try fixtureURL(after: "--probe-html")
    let pdfURL = try fixtureURL(after: "--probe-pdf")
    let unicodeHTMLURL = try fixtureURL(after: "--probe-unicode-html")
    var restoreTabID: UUID?
    if arguments.contains("--probe-restore-tab") {
      guard let id = UUID(uuidString: try arguments.requiredValue(after: "--probe-restore-tab"))
      else { throw Failure("Invalid saved tab ID.") }
      restoreTabID = id
    }
    if arguments.contains("--probe-html-grant") {
      // Only the initial process gets a bookmark on stdin. Neither a grant path nor the
      // caller's data directory can select a file to read.
      var stale = false
      guard restoreTabID == nil,
        try arguments.requiredValue(after: "--probe-html-grant") == "-",
        let grant = try grantInput.readToEnd(), !grant.isEmpty,
        let granted = try? URL(
          resolvingBookmarkData: grant, options: [.withoutUI, .withoutMounting],
          relativeTo: nil, bookmarkDataIsStale: &stale),
        !stale, granted.resolvingSymlinksInPath().standardizedFileURL == htmlURL
      else { throw Failure("Invalid initial HTML access grant.") }
      // Keep the URL that carries the access grant, even when /private/tmp normalized to /tmp.
      htmlURL = granted
    }
    if arguments.contains("--probe-require-scope") {
      guard restoreTabID != nil, !FileManager.default.isReadableFile(atPath: htmlURL.path)
      else { throw Failure("Cold restore must start without access to the HTML file.") }
    }
    return LocalFileTabProbeConfiguration(
      frameworkURL: framework,
      outputURL: URL(filePath: try arguments.requiredValue(after: "--probe-output")),
      dataRoot: URL(
        filePath: try arguments.requiredValue(after: "--probe-data-dir"),
        directoryHint: .isDirectory),
      htmlURL: htmlURL,
      pdfURL: pdfURL,
      unicodeHTMLURL: unicodeHTMLURL, restoreTabID: restoreTabID)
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
  static let restoredHTMLTitle = "Local HTML Restored"
  static let initialChecks = [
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
    "bookmarkSaved",
    "windowsHidden",
  ]
  static let restoreChecks = [
    "supportsOpenFileTab",
    "savedTabRestored",
    "scopeHeld",
    "restoredHTMLLoaded",
    "scopeReleased",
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

  static func matchesSavedTab(_ tab: BrowserTab?, id: UUID, requested: URL) -> Bool {
    guard let tab, tab.id == id,
      tab.url.resolvingSymlinksInPath().standardizedFileURL
        == requested.resolvingSymlinksInPath().standardizedFileURL
    else { return false }
    return tab.fileBookmark?.isEmpty == false
  }

  static func failedChecks(checks: [String: Bool], required: [String]) -> [String] {
    required.filter { checks[$0] == false }
  }

  static func notRunChecks(checks: [String: Bool], required: [String]) -> [String] {
    required.filter { checks[$0] == nil }
  }

  static func passed(checks: [String: Bool], required: [String], error: String?, exitCode: Int32)
    -> Bool
  {
    error == nil && exitCode == 0 && !required.isEmpty && required.allSatisfy { checks[$0] == true }
  }
}
