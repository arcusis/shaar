// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import QuickLook
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

struct RecentDownloadsPopover: View {
  let items: [BrowserDownload]
  let profileID: UUID
  let selectedProfileID: () -> UUID
  let dragURL: (BrowserDownload) -> URL?
  let dismiss: () -> Void
  let backdrop: Color
  private let referenceDate: Date

  static func progressAccessibilityValue(
    for item: BrowserDownload, language: BrowserLanguage
  ) -> String? {
    guard item.state == .downloading, !item.dangerous, let progress = item.progress else {
      return nil
    }
    return BrowserLocalization.plural(
      "%d percent", count: Int((progress * 100).rounded()),
      table: "Panels", language: language)
  }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var quickLookURL: URL?
  @State private var revealed = false
  @State private var thumbnails: [String: NSImage] = [:]

  init(
    items: [BrowserDownload], profileID: UUID, selectedProfileID: @escaping () -> UUID,
    dragURL: @escaping (BrowserDownload) -> URL?, dismiss: @escaping () -> Void,
    backdrop: Color = Color(nsColor: .windowBackgroundColor),
    referenceDate: Date = .now, animatesReveal: Bool = true
  ) {
    self.items = items
    self.profileID = profileID
    self.selectedProfileID = selectedProfileID
    self.dragURL = dragURL
    self.dismiss = dismiss
    self.backdrop = backdrop
    self.referenceDate = referenceDate
    _revealed = State(initialValue: !animatesReveal)
  }

  var body: some View {
    // Arc lists the newest download closest to the footer.
    let shown = Self.presentedItems(items)
    VStack(alignment: .leading, spacing: 10) {
      if shown.isEmpty {
        Text(PanelsL10n.string("No recent downloads")).font(.callout).foregroundStyle(.secondary)
          .padding(.vertical, 8)
      } else {
        ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
          row(item)
            .opacity(revealed ? 1 : 0)
            .offset(y: revealed || reduceMotion ? 0 : 16)
            .animation(
              reduceMotion ? nil : revealAnimation(stepsFromFooter: shown.count - 1 - index),
              value: revealed)
        }
      }
    }
    .padding(.horizontal, 2)
    .padding(.top, 36)
    .padding(.bottom, 6)
    .frame(width: 212, alignment: .leading)
    .background(backdrop)
    .quickLookPreview($quickLookURL)
    .onChange(of: selectedProfileID()) { _, _ in quickLookURL = nil }
    .onDisappear { quickLookURL = nil }
    .onAppear { revealed = true }
    .onExitCommand(perform: dismiss)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(PanelsL10n.string("Recent downloads for current profile"))
  }

  static func presentedItems(_ items: [BrowserDownload]) -> [BrowserDownload] {
    Array(items.prefix(5).reversed())
  }

  private func revealAnimation(stepsFromFooter: Int) -> Animation {
    return .spring(response: 0.32, dampingFraction: 0.82)
      .delay(Double(stepsFromFooter) * 0.035)
  }

  private func row(_ item: BrowserDownload) -> some View {
    let stateLabel = LibraryDownloadQuery.status(item)
    let isPlainFinished = item.state == .finished && !item.dangerous
    return HStack(alignment: .center, spacing: 12) {
      preview(item)
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.filename)
          .font(.system(size: 14, weight: .medium))
          .lineLimit(1)
          .truncationMode(.middle)
        if isPlainFinished {
          Text(relativeAge(item))
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else {
          Text(stateLabel)
            .font(.system(size: 12))
            .foregroundStyle(.primary)
            .lineLimit(1)
          if item.state == .downloading && !item.dangerous {
            if let progress = item.progress {
              ProgressView(value: progress)
                .accessibilityLabel(DownloadAccessibility.progressLabel(filename: item.filename))
            } else if !item.paused {
              ProgressView().controlSize(.small)
                .accessibilityLabel(DownloadAccessibility.progressLabel(filename: item.filename))
            }
            Text(LibraryDownloadQuery.byteStatus(item)).font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
      }
      Spacer(minLength: 0)
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      isPlainFinished
        ? "\(item.filename), \(relativeAge(item))"
        : accessibilityLabel(for: item, stateLabel: stateLabel)
    )
    .contextMenu { fileActions(item) }
    .accessibilityActions { accessibilityFileActions(item) }
    .task(id: item.state.rawValue) { await loadThumbnail(item) }
    .onDrag {
      guard let url = fileURL(for: item) else {
        return NSItemProvider()
      }
      return DownloadDragItemProvider.make(for: url)
    }
  }

  private func fileURL(for item: BrowserDownload) -> URL? {
    guard item.canOpen, item.profileID == profileID, selectedProfileID() == profileID else {
      return nil
    }
    return dragURL(item)
  }

  @ViewBuilder
  private func fileActions(_ item: BrowserDownload) -> some View {
    if fileURL(for: item) != nil {
      Button(PanelsL10n.string("Quick Look"), icon: .quickLook) {
        quickLookURL = fileURL(for: item)
      }
      Button(PanelsL10n.string("Show in Finder"), icon: .showInFinder) {
        guard let url = fileURL(for: item) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
    }
  }

  @ViewBuilder
  private func accessibilityFileActions(_ item: BrowserDownload) -> some View {
    if fileURL(for: item) != nil {
      Button(PanelsL10n.string("Quick Look")) { quickLookURL = fileURL(for: item) }
      Button(PanelsL10n.string("Show in Finder")) {
        guard let url = fileURL(for: item) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
    }
  }

  @ViewBuilder
  private func preview(_ item: BrowserDownload) -> some View {
    if item.dangerous {
      Image(systemName: "exclamationmark.shield")
        .font(.system(size: 20))
        .foregroundStyle(.secondary)
    } else if let thumbnail = thumbnails[item.id] {
      Image(nsImage: thumbnail)
        .resizable()
        .interpolation(.high)
        .aspectRatio(contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    } else {
      Image(nsImage: fileIcon(for: item))
        .resizable()
        .interpolation(.high)
        .aspectRatio(contentMode: .fit)
    }
  }

  private func loadThumbnail(_ item: BrowserDownload) async {
    guard item.state == .finished, !item.dangerous, thumbnails[item.id] == nil,
      let url = dragURL(item)
    else { return }
    let request = QLThumbnailGenerator.Request(
      fileAt: url, size: CGSize(width: 44, height: 44),
      scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .all)
    guard let image = await RecentDownloadThumbnail.generate(request), !Task.isCancelled,
      selectedProfileID() == profileID
    else { return }
    thumbnails[item.id] = image
  }

  private func accessibilityLabel(for item: BrowserDownload, stateLabel: String) -> String {
    let progress = Self.progressAccessibilityValue(for: item, language: .currentLaunchLanguage)
    let details =
      item.state == .downloading && !item.dangerous
      ? [progress, LibraryDownloadQuery.byteStatus(item)].compactMap { $0 } : []
    let formatter = ListFormatter()
    formatter.locale = PanelsL10n.formattingLocale()
    return formatter.string(from: [item.filename, stateLabel] + details + [relativeAge(item)])
      ?? ([item.filename, stateLabel] + details + [relativeAge(item)]).joined(separator: ", ")
  }

  static func progressLabel(for progress: Double?) -> String? {
    guard let progress else { return nil }
    return PanelsL10n.plural("%d percent", count: Int((progress * 100).rounded()))
  }

  private func relativeAge(_ item: BrowserDownload) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .full
    formatter.locale = PanelsL10n.formattingLocale()
    return formatter.localizedString(
      for: Date(timeIntervalSince1970: item.startTime), relativeTo: referenceDate)
  }

  private func fileIcon(for item: BrowserDownload) -> NSImage {
    let extensionName = (item.filename as NSString).pathExtension.lowercased()
    guard let type = UTType(filenameExtension: extensionName)
    else { return NSWorkspace.shared.icon(for: .data) }
    return NSWorkspace.shared.icon(for: type)
  }
}

private enum RecentDownloadThumbnail {
  @MainActor
  static func generate(_ request: QLThumbnailGenerator.Request) async -> NSImage? {
    let handle = RecentDownloadThumbnailRequest(request)
    let completion = CancellableContinuation<RecentThumbnailResult?, Never>()
    let result = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        completion.install(continuation)
        guard !Task.isCancelled else {
          completion.resume(returning: nil)
          return
        }
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
          completion.resume(
            returning: representation.map {
              RecentThumbnailResult(NSImage(cgImage: $0.cgImage, size: .zero))
            })
        }
      }
    } onCancel: {
      Task { @MainActor in handle.cancel() }
      completion.resume(returning: nil)
    }
    return result?.image
  }
}

private struct RecentThumbnailResult: @unchecked Sendable {
  let image: NSImage

  init(_ image: NSImage) { self.image = image }
}

private final class RecentDownloadThumbnailRequest: @unchecked Sendable {
  private let request: QLThumbnailGenerator.Request

  init(_ request: QLThumbnailGenerator.Request) { self.request = request }

  func cancel() { QLThumbnailGenerator.shared.cancel(request) }
}

/// Builds a drag item provider that exports the real on-disk `file://` URL directly
/// (`public.file-url`) instead of `NSItemProvider(contentsOf:)`, which causes Foundation
/// to materialize a temporary `.com.apple.Foundation.NSItemProvider.<random>.<ext>` copy
/// that breaks previews and filenames in apps like WhatsApp, Slack, and Finder.
enum DownloadDragItemProvider {
  static func make(for fileURL: URL) -> NSItemProvider {
    let standardized = fileURL.standardizedFileURL
    let provider = NSItemProvider(object: standardized as NSURL)
    provider.suggestedName = standardized.lastPathComponent
    return provider
  }
}
