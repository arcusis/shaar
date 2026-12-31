// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation

/// Which viewer renders a local file. Shared by the Library file viewer pane and file tabs.
enum FileViewerEngine: Equatable, Sendable {
  case chromium
  case quickLook
  case plainText
  case staticImage
  case message(FileViewerMessageReason)
}

enum FileViewerMessageReason: Equatable, Sendable {
  case activeWebDocument
  case unsupported
  case missing
  case unreadable
  case tooLarge(byteCount: Int64, limitBytes: Int64)
}

struct FileViewerResolution: Equatable, Sendable {
  let url: URL
  let engine: FileViewerEngine
  let byteCount: Int64?
  let isCSVTruncatedPreview: Bool
  let isOfficeOrIWork: Bool
  let defaultAppName: String?
}

/// Shared viewer classification table and off-main-thread file inspection.
enum FileViewerKind {
  /// Text and source files above 10 MB fall back to the message view.
  static let textSizeLimitBytes: Int64 = 10 * 1024 * 1024
  /// Office and iWork files above 100 MB fall back to the message view.
  static let officeSizeLimitBytes: Int64 = 100 * 1024 * 1024
  /// Quick Look truncates large CSV previews; show a banner above ~940 KB.
  static let csvPartialBannerThresholdBytes: Int64 = 940 * 1024
  /// Number of leading bytes inspected to distinguish UTF-8 TypeScript from binary MPEG-TS.
  static let utf8SampleByteCount = 64 * 1024

  /// Viewer 1 (Chromium): PDF, raster web images, verified inline text/code, and web media.
  /// Never includes active markup (`.html`, `.htm`, `.svg`, `.xml`) or extensions Chromium
  /// would download instead of rendering inline.
  static let chromiumExtensions: Set<String> = chromiumMediaAndDocumentExtensions.union(
    chromiumTextExtensions)

  static let chromiumMediaAndDocumentExtensions: Set<String> = [
    "pdf",
    "png", "jpg", "jpeg", "webp", "gif",
    "mp4", "mp3", "webm", "mkv", "opus",
  ]

  /// Extensions that Chromium + macOS UTType deterministically map to `text/*` or
  /// `application/json` and render inline as plain text (never executing scripts or downloading).
  static let chromiumTextExtensions: Set<String> = [
    "txt", "md", "markdown", "json",
    "js", "mjs", "css",
    "py", "rb", "php", "pl", "pm",
  ]

  /// Active HTML documents: never live-previewed in the pane; show a message view with
  /// "Open as tab" and "Open in app" so the user decides.
  static let activeWebDocumentExtensions: Set<String> = [
    "html", "htm",
  ]

  /// Markup rendered strictly as native read-only plain text (never as a live Chromium document).
  static let plainTextExtensions: Set<String> = ["xml"]

  /// Vector graphics rendered offline via `NSImage` (never live Chromium or Quick Look web views).
  static let staticImageExtensions: Set<String> = ["svg"]

  /// Extensions subject to the 10 MB text/markup size cap.
  static let textCappedExtensions: Set<String> =
    chromiumTextExtensions
    .union(plainTextExtensions)
    .union(staticImageExtensions)

  /// Viewer 2 (`QLPreviewView` with `autostarts = false`): Office, iWork, CSV, HEIC, MOV, SVG.
  static let officeAndIWorkExtensions: Set<String> = [
    "doc", "docx", "ppt", "pptx", "xls", "xlsx",
    "pages", "numbers", "key",
    "csv",
  ]

  static let quickLookMediaExtensions: Set<String> = [
    "heic", "mov",
  ]

  static let quickLookExtensions: Set<String> = officeAndIWorkExtensions.union(
    quickLookMediaExtensions)

  /// Known archive, installer, and binary extensions that Chromium cannot render and would
  /// trigger a download loop for when opened as a `file://` tab. Unknown and extensionless files
  /// are intentionally excluded so Chromium keeps rendering them as in 0.3.7.
  static let downloadTriggerExtensions: Set<String> = [
    "zip", "dmg", "pkg", "mpkg", "tar", "gz", "gzip", "tgz",
    "bz2", "tbz", "tbz2", "xz", "txz", "zst", "7z", "rar", "cab",
    "iso", "img", "cdr", "sparseimage", "sparsebundle",
    "exe", "msi", "deb", "rpm", "apk", "ipa", "jar", "war", "ear",
    "bin", "dll", "so", "dylib", "crx", "xpi",
    "psd", "ai", "sketch", "fig", "blend",
    "sqlite", "sqlite3", "db",
    "ttf", "otf", "woff", "woff2",
    "torrent", "epub", "mobi",
  ]

  /// Pure extension lookup for the shared viewer table. For `.ts`, callers must still
  /// verify UTF-8 content off the main thread so binary MPEG-TS never enters Quick Look.
  static func baseEngine(forExtension rawExtension: String) -> FileViewerEngine {
    let ext = rawExtension.lowercased()
    if activeWebDocumentExtensions.contains(ext) { return .message(.activeWebDocument) }
    if plainTextExtensions.contains(ext) { return .plainText }
    if staticImageExtensions.contains(ext) { return .staticImage }
    if chromiumExtensions.contains(ext) { return .chromium }
    if quickLookExtensions.contains(ext) { return .quickLook }
    return .message(.unsupported)
  }

  /// Whether a file extension can be opened directly as a Chromium tab in `#4601`
  /// (before `#4602`/`#4617` adds native file tabs for Quick Look formats).
  static func canOpenAsTab(forExtension rawExtension: String) -> Bool {
    let ext = rawExtension.lowercased()
    return chromiumExtensions.contains(ext)
      || activeWebDocumentExtensions.contains(ext)
      || plainTextExtensions.contains(ext)
  }

  enum NarrowWindowOpenAction: Equatable, Sendable {
    case openAsTab
    case openInDefaultApp
    case revealInFinder
  }

  /// Safe single-click action when the window is too narrow for the file viewer pane:
  /// tab-eligible types open as a tab, Quick Look document/media types open in their default app,
  /// and everything else (`.command`, `.sh`, `.jar`, `.pkg`, `.dmg`, `.app`, `.zip`, extensionless)
  /// is revealed in Finder rather than executed.
  static func narrowWindowAction(forExtension rawExtension: String) -> NarrowWindowOpenAction {
    let ext = rawExtension.lowercased()
    if canOpenAsTab(forExtension: ext) { return .openAsTab }
    if quickLookExtensions.contains(ext) || staticImageExtensions.contains(ext) {
      return .openInDefaultApp
    }
    return .revealInFinder
  }

  /// Quick Look extensions routed to the native viewer in normal browser tabs.
  /// `.svg` stays in Chromium for normal tabs (unlike the Library preview pane).
  static let tabQuickLookExtensions: Set<String> = officeAndIWorkExtensions.union(["heic", "mov"])

  /// Extension lookup for normal browser tabs. Only Quick Look formats (Office, iWork, CSV, HEIC,
  /// MOV) and known download-triggering archives/installers/binaries route to the native viewer;
  /// everything else (including unknown and extensionless files) stays in Chromium.
  static func tabBaseEngine(forExtension rawExtension: String) -> FileViewerEngine {
    let ext = rawExtension.lowercased()
    if tabQuickLookExtensions.contains(ext) { return .quickLook }
    if downloadTriggerExtensions.contains(ext) { return .message(.unsupported) }
    return .chromium
  }

  /// Size cap in bytes for a given extension, or `nil` when no cap applies.
  static func sizeLimitBytes(
    forExtension rawExtension: String, applyTextSizeLimit: Bool = true
  ) -> Int64? {
    let ext = rawExtension.lowercased()
    if applyTextSizeLimit, textCappedExtensions.contains(ext) { return textSizeLimitBytes }
    if officeAndIWorkExtensions.contains(ext) { return officeSizeLimitBytes }
    return nil
  }

  /// Validates that a leading file sample is UTF-8 text (rejects NUL bytes and invalid sequences).
  /// Strips a single incomplete trailing UTF-8 sequence when the sample was truncated at a cap.
  static func isValidUTF8TextSample(_ data: Data, wasTruncated: Bool = false) -> Bool {
    if data.isEmpty { return true }
    if data.contains(0x00) { return false }
    if String(data: data, encoding: .utf8) != nil { return true }
    guard wasTruncated else { return false }
    // A 64 KB slice can split a 2-4 byte UTF-8 character at the boundary.
    let maxTrim = min(3, data.count)
    for trim in 1...maxTrim {
      if String(data: data.dropLast(trim), encoding: .utf8) != nil {
        return true
      }
    }
    return false
  }

  /// Resolves the viewer engine, file size caps, `.ts` content check, CSV truncation banner,
  /// and default app name strictly off the main actor.
  @concurrent static func resolve(
    _ url: URL,
    applyTextSizeLimit: Bool = true,
    defaultAppNameProvider: @Sendable (URL) -> String? = FileViewerKind.defaultAppName(for:)
  ) async -> FileViewerResolution {
    let standardized = url.standardizedFileURL
    let ext = standardized.pathExtension.lowercased()
    let isOfficeOrIWork = officeAndIWorkExtensions.contains(ext)
    let appName = defaultAppNameProvider(standardized)

    guard standardized.isFileURL else {
      return FileViewerResolution(
        url: standardized, engine: .message(.unsupported), byteCount: nil,
        isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: appName)
    }

    let path = standardized.path
    guard FileManager.default.fileExists(atPath: path) else {
      return FileViewerResolution(
        url: standardized, engine: .message(.missing), byteCount: nil,
        isCSVTruncatedPreview: false, isOfficeOrIWork: isOfficeOrIWork, defaultAppName: appName)
    }

    let values = try? standardized.resourceValues(forKeys: [
      .isRegularFileKey, .isDirectoryKey, .isPackageKey, .isReadableKey, .fileSizeKey,
    ])
    let isPackage = values?.isPackage == true
    let isRegular = values?.isRegularFile == true
    let isReadable =
      values?.isReadable == true || FileManager.default.isReadableFile(atPath: path)

    // iWork documents (.pages, .numbers, .key) can be packages on disk.
    guard isReadable, isRegular || (isPackage && isOfficeOrIWork) else {
      return FileViewerResolution(
        url: standardized, engine: .message(.unreadable), byteCount: nil,
        isCSVTruncatedPreview: false, isOfficeOrIWork: isOfficeOrIWork, defaultAppName: appName)
    }

    let byteCount: Int64?
    if isPackage && !isRegular {
      byteCount = packageByteSize(at: standardized)
    } else if let size = values?.fileSize {
      byteCount = Int64(size)
    } else if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
      let size = attrs[.size] as? NSNumber
    {
      byteCount = size.int64Value
    } else {
      byteCount = nil
    }

    // In normal browser tabs (`applyTextSizeLimit == false`), inspect `.ts` off the main thread:
    // valid UTF-8 TypeScript routes to Chromium while binary MPEG-TS routes to the message view.
    if !applyTextSizeLimit, ext == "ts" {
      guard let handle = try? FileHandle(forReadingFrom: standardized) else {
        return FileViewerResolution(
          url: standardized, engine: .message(.unreadable), byteCount: byteCount,
          isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: appName)
      }
      defer { try? handle.close() }
      let sample = (try? handle.read(upToCount: utf8SampleByteCount)) ?? Data()
      let truncated = (byteCount ?? Int64(sample.count)) > Int64(sample.count)
      let engine: FileViewerEngine =
        isValidUTF8TextSample(sample, wasTruncated: truncated)
        ? .chromium : .message(.unsupported)
      return FileViewerResolution(
        url: standardized, engine: engine, byteCount: byteCount,
        isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: appName)
    }

    let base = baseEngine(forExtension: ext)
    if case .message = base {
      return FileViewerResolution(
        url: standardized, engine: base, byteCount: byteCount,
        isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: appName)
    }

    if let limit = sizeLimitBytes(forExtension: ext, applyTextSizeLimit: applyTextSizeLimit),
      let byteCount, byteCount > limit
    {
      return FileViewerResolution(
        url: standardized, engine: .message(.tooLarge(byteCount: byteCount, limitBytes: limit)),
        byteCount: byteCount, isCSVTruncatedPreview: false, isOfficeOrIWork: isOfficeOrIWork,
        defaultAppName: appName)
    }

    if base == .plainText {
      guard let handle = try? FileHandle(forReadingFrom: standardized) else {
        return FileViewerResolution(
          url: standardized, engine: .message(.unreadable), byteCount: byteCount,
          isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: appName)
      }
      defer { try? handle.close() }
      let sample = (try? handle.read(upToCount: utf8SampleByteCount)) ?? Data()
      let truncated = (byteCount ?? Int64(sample.count)) > Int64(sample.count)
      guard isValidUTF8TextSample(sample, wasTruncated: truncated) else {
        return FileViewerResolution(
          url: standardized, engine: .message(.unreadable), byteCount: byteCount,
          isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: appName)
      }
      return FileViewerResolution(
        url: standardized, engine: .plainText, byteCount: byteCount,
        isCSVTruncatedPreview: false, isOfficeOrIWork: false, defaultAppName: appName)
    }

    let isCSVTruncated =
      ext == "csv" && (byteCount ?? 0) > csvPartialBannerThresholdBytes

    return FileViewerResolution(
      url: standardized, engine: base, byteCount: byteCount,
      isCSVTruncatedPreview: isCSVTruncated, isOfficeOrIWork: isOfficeOrIWork,
      defaultAppName: appName)
  }

  private static func packageByteSize(at url: URL) -> Int64? {
    guard
      let enumerator = FileManager.default.enumerator(
        at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
        options: [.skipsHiddenFiles])
    else { return nil }
    var total: Int64 = 0
    for case let child as URL in enumerator {
      if let values = try? child.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
        values.isRegularFile == true, let size = values.fileSize
      {
        total += Int64(size)
        if total > officeSizeLimitBytes { return total }
      }
    }
    return total
  }

  static func defaultAppName(for url: URL) -> String? {
    guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
    let name = appURL.deletingPathExtension().lastPathComponent
    return name.isEmpty ? nil : name
  }
}
