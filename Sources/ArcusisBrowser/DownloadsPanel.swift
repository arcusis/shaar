// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import QuickLook
import SwiftUI

enum DownloadAccessibility {
  static func progressLabel(
    filename: String, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Download progress for %@", table: "Panels", language: language,
      arguments: [.string(filename)])
  }
}

struct DownloadsPanel: View {
  static let headingTraits: AccessibilityTraits = .isHeader
  let store: BrowserStore
  let engine: BrowserEngine
  let profileID: UUID
  @State private var quickLookURL: URL?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text(PanelsL10n.string("Downloads")).font(.title2.weight(.semibold))
            .accessibilityAddTraits(Self.headingTraits)
          Text(profileLine).font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        Button(PanelsL10n.string("Done"), role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      if store.session.selectedSpace.profileID != profileID {
        ContentUnavailableView(
          PanelsL10n.string("Profile changed"), systemImage: "person.crop.circle")
      } else if items.isEmpty {
        ContentUnavailableView(
          PanelsL10n.string("No downloads"), systemImage: "arrow.down.circle",
          description: Text(PanelsL10n.string("Downloads for this profile appear here.")))
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
              row(item).padding(.vertical, 12)
              Divider()
            }
          }
        }
      }
      if let notice = engine.downloads.notices[profileID] {
        Text(notice).font(.callout).foregroundStyle(.secondary)
      }
    }
    .padding(24).frame(width: 560, height: 440)
    .background(Color(nsColor: .windowBackgroundColor))
    .quickLookPreview($quickLookURL)
    .onChange(of: store.session.selectedSpace.profileID) { _, _ in quickLookURL = nil }
    .onDisappear { quickLookURL = nil }
  }

  private func previewURL(for item: BrowserDownload) -> URL? {
    LibraryDownloadQuery.quickLookURL(
      for: item, profileID: profileID, currentProfileID: store.session.selectedSpace.profileID,
      downloads: engine.downloads)
  }

  private var items: [BrowserDownload] { engine.downloads.items(in: profileID) }
  private var profileLine: String {
    guard let profile = store.session.profiles.first(where: { $0.id == profileID }) else {
      return PanelsL10n.string("Unavailable profile")
    }
    return PanelsL10n.format("%@ profile", .string(profile.name))
  }

  private func row(_ item: BrowserDownload) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: item.dangerous ? "exclamationmark.shield" : "doc")
        .font(.title2).foregroundStyle(.secondary).frame(width: 28)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 5) {
        Text(item.filename).font(.headline).lineLimit(1).truncationMode(.middle)
        Text(
          PanelsL10n.format(
            "%@ · %@", .string(item.source), .string(LibraryDownloadQuery.status(item)))
        )
        .font(.caption).foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityAddTraits(.updatesFrequently)
        if item.state == .downloading && !item.dangerous {
          if let progress = item.progress {
            ProgressView(value: progress)
              .accessibilityLabel(DownloadAccessibility.progressLabel(filename: item.filename))
          } else {
            ProgressView().controlSize(.small)
              .accessibilityLabel(DownloadAccessibility.progressLabel(filename: item.filename))
          }
          Text(LibraryDownloadQuery.byteStatus(item)).font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        if item.dangerous {
          Text(PanelsL10n.string("Blocked by the browser. This file cannot be opened here."))
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if item.canOpen {
        Button {
          quickLookURL = previewURL(for: item)
          if quickLookURL == nil { engine.downloads.fileActionFailed(profileID: profileID) }
        } label: {
          Image(systemName: "eye")
        }
        .disabled(previewURL(for: item) == nil)
        .help(PanelsL10n.string("Quick Look"))
        .accessibilityLabel(PanelsL10n.format("Quick Look %@", .string(item.filename)))
        Button {
          engine.revealDownload(item.id, profileID: profileID, open: true)
        } label: {
          Image(systemName: "arrow.up.forward.square")
        }
        .help(PanelsL10n.string("Open file"))
        .accessibilityLabel(PanelsL10n.format("Open %@", .string(item.filename)))
        Button {
          engine.revealDownload(item.id, profileID: profileID, open: false)
        } label: {
          Image(systemName: "folder")
        }
        .help(PanelsL10n.string("Show in Finder"))
        .accessibilityLabel(PanelsL10n.format("Show %@ in Finder", .string(item.filename)))
      }
      ForEach(item.actions, id: \.rawValue) { action in
        Button {
          engine.downloads.perform(
            action, id: item.id, profileID: profileID,
            selectedProfileID: store.session.selectedSpace.profileID)
        } label: {
          Image(systemName: symbol(action))
        }
        .help(LibraryDownloadQuery.actionLabel(action))
        .accessibilityLabel(
          PanelsL10n.format(
            "%@: %@", .string(LibraryDownloadQuery.actionLabel(action)), .string(item.filename)))
      }
    }
    .buttonStyle(.borderless)
    .controlSize(.small)
  }

  private func symbol(_ action: DownloadAction) -> String {
    switch action {
    case .pause: "pause.fill"
    case .resume: "play.fill"
    case .cancel: "xmark"
    case .remove: "minus.circle"
    }
  }
}
