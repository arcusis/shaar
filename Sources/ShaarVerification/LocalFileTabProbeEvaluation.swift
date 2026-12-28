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
    arguments: [String], executableURL: URL?
  ) throws -> LocalFileTabProbeConfiguration {
    let framework = URL(filePath: try arguments.requiredValue(after: "--probe-framework"))
    guard let executableURL,
      ShaarFirstTabProbe.isBundledFramework(framework, for: executableURL)
    else { throw Failure("The probe requires Shaar Verification.app and its bundled engine.") }
    let dataRoot = URL(
      filePath: try arguments.requiredValue(after: "--probe-data-dir"), directoryHint: .isDirectory
    ).standardizedFileURL.resolvingSymlinksInPath()
    func fixtureURL(after flag: String, in folder: URL) throws -> URL {
      let rawURL = URL(filePath: try arguments.requiredValue(after: flag))
      let resolved = rawURL.standardizedFileURL.resolvingSymlinksInPath()
      guard NavigationInput.isLocalFileURL(rawURL), NavigationInput.isLocalFileURL(resolved) else {
        throw Failure("Invalid local file fixture URL: \(rawURL.absoluteString)")
      }
      guard !rawURL.pathComponents.contains(".."), resolved.path.hasPrefix(folder.path + "/")
      else { throw Failure("\(flag) must stay inside the probe folder.") }
      return resolved
    }
    let hasGrant = arguments.contains("--probe-html-grant")
    let requiresScope = arguments.contains("--probe-require-scope")
    // The sandbox runner creates a matching folder outside its writable container so that
    // cold restore must acquire a security scope. Never take that folder from --probe-html.
    let htmlRoot: URL
    if hasGrant || requiresScope {
      guard dataRoot.lastPathComponent.hasPrefix("arcusis-local-file-probe-") else {
        throw Failure("Sandbox HTML requires a per-run probe folder.")
      }
      htmlRoot = URL(filePath: "/tmp", directoryHint: .isDirectory)
        .appending(component: dataRoot.lastPathComponent, directoryHint: .isDirectory)
    } else {
      htmlRoot = dataRoot
    }
    var htmlURL = try fixtureURL(after: "--probe-html", in: htmlRoot)
    let pdfURL = try fixtureURL(after: "--probe-pdf", in: dataRoot)
    let unicodeHTMLURL = try fixtureURL(after: "--probe-unicode-html", in: dataRoot)
    var restoreTabID: UUID?
    if arguments.contains("--probe-restore-tab") {
      guard let id = UUID(uuidString: try arguments.requiredValue(after: "--probe-restore-tab"))
      else { throw Failure("Invalid saved tab ID.") }
      restoreTabID = id
    }
    if requiresScope {
      let path = htmlURL.path
      guard path == htmlRoot.appending(path: "local-proof.html").path else {
        throw Failure("Cold restore requires the probe's HTML fixture.")
      }
      guard restoreTabID != nil, !FileManager.default.isReadableFile(atPath: path)
      else { throw Failure("Cold restore must start without access to the HTML file.") }
    }
    if hasGrant {
      let grant = try fixtureURL(after: "--probe-html-grant", in: dataRoot)
      var stale = false
      guard restoreTabID == nil,
        let granted = try? URL(
          resolvingBookmarkData: Data(contentsOf: grant), options: [.withoutUI, .withoutMounting],
          relativeTo: nil, bookmarkDataIsStale: &stale),
        granted.standardizedFileURL.resolvingSymlinksInPath() == htmlURL, !stale
      else { throw Failure("Invalid initial HTML access grant.") }
      htmlURL = granted
    }
    return LocalFileTabProbeConfiguration(
      frameworkURL: framework,
      outputURL: URL(filePath: try arguments.requiredValue(after: "--probe-output")),
      dataRoot: dataRoot,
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
