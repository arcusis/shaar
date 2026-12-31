// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

/// Distinguishes copy and layout between the Library preview pane and a normal browser tab.
enum FileViewerSurface: Equatable, Sendable {
  case pane
  case tab
}

/// Shared copy formatting for `FileViewerPane` and `NativeFileTabView`.
enum FileViewerStrings {
  static func openInAppTitle(for resolution: FileViewerResolution) -> String {
    if let appName = resolution.defaultAppName, !appName.isEmpty {
      return PanelsL10n.format("Open in %@", .string(appName))
    }
    return PanelsL10n.string("Open in default app")
  }

  static func messageTitle(for resolution: FileViewerResolution) -> String {
    switch resolution.engine {
    case .message(.activeWebDocument):
      return PanelsL10n.string("Open HTML file as a tab")
    case .message(.missing):
      return PanelsL10n.string("File not found")
    case .message(.unreadable):
      return PanelsL10n.string("Cannot read this file")
    case .message(.tooLarge):
      return PanelsL10n.string("File is too large to preview")
    case .message(.unsupported), .chromium, .quickLook, .plainText, .staticImage:
      return PanelsL10n.string("Preview unavailable")
    }
  }

  static func messageDescription(
    for resolution: FileViewerResolution, surface: FileViewerSurface
  ) -> String {
    switch resolution.engine {
    case .message(.activeWebDocument):
      return PanelsL10n.string(
        "HTML files can run scripts and load remote content. Open it as a tab or in its own app instead."
      )
    case .message(.missing):
      return PanelsL10n.string("This file may have been moved or deleted.")
    case .message(.unreadable):
      return PanelsL10n.string("Shaar could not read this file. Open it in its own app instead.")
    case .message(.tooLarge(let byteCount, let limitBytes)):
      let sizeText = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
      let limitText = ByteCountFormatter.string(fromByteCount: limitBytes, countStyle: .file)
      return PanelsL10n.format(
        "This file is %@ (preview limit is %@). Open it in its own app instead.",
        .string(sizeText), .string(limitText))
    case .message(.unsupported), .chromium, .quickLook, .plainText, .staticImage:
      switch surface {
      case .pane:
        return PanelsL10n.string(
          "Shaar cannot show this file type in the preview pane. Open it in its own app instead.")
      case .tab:
        return PanelsL10n.string(
          "Shaar cannot show this file type. Open it in its own app instead.")
      }
    }
  }
}

/// Shared inline notice bar used above file previews in both the pane and normal tabs.
struct FileViewerBannerRow: View {
  let icon: String
  let text: String
  let actionTitle: String
  let action: () -> Void
  let onDismiss: (() -> Void)?

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: icon)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(text)
        .font(.system(size: 12))
        .foregroundStyle(.primary)
        .lineLimit(2)
      Spacer(minLength: 4)
      Button(action: action) {
        Text(actionTitle)
          .foregroundStyle(.primary)
      }
      .buttonStyle(.bordered)
      .tint(nil)
      .controlSize(.small)
      if let onDismiss {
        Button {
          onDismiss()
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 10, weight: .semibold))
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(PanelsL10n.string("Dismiss"))
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .background(Color.accentColor.opacity(0.08))
    .overlay(alignment: .bottom) {
      Divider().opacity(0.35)
    }
  }
}

/// Shared CSV-truncation and Quick Look find notices for both `FileViewerPane` and `NativeFileTabView`.
struct FileViewerBanners: View {
  let resolution: FileViewerResolution?
  let showQuickLookFindNotice: Bool
  let isQuickLook: Bool
  var canOpenAsTab: Bool = false
  let onOpenInDefaultApp: () -> Void
  var onOpenAsTab: (() -> Void)? = nil
  let onDismissFindNotice: () -> Void

  var body: some View {
    if let resolution, resolution.isCSVTruncatedPreview {
      FileViewerBannerRow(
        icon: "doc.text.magnifyingglass",
        text: PanelsL10n.string("Only the first part is shown"),
        actionTitle: FileViewerStrings.openInAppTitle(for: resolution),
        action: onOpenInDefaultApp,
        onDismiss: nil
      )
    }
    if showQuickLookFindNotice {
      if isQuickLook, let resolution {
        FileViewerBannerRow(
          icon: "magnifyingglass",
          text: PanelsL10n.string("Searching and copying are unavailable in this preview."),
          actionTitle: FileViewerStrings.openInAppTitle(for: resolution),
          action: onOpenInDefaultApp,
          onDismiss: onDismissFindNotice
        )
      } else if canOpenAsTab, let onOpenAsTab {
        FileViewerBannerRow(
          icon: "magnifyingglass",
          text: PanelsL10n.string("Open as tab to search in this file."),
          actionTitle: PanelsL10n.string("Open as tab"),
          action: onOpenAsTab,
          onDismiss: onDismissFindNotice
        )
      } else if let resolution {
        FileViewerBannerRow(
          icon: "magnifyingglass",
          text: PanelsL10n.string("Searching and copying are unavailable in this preview."),
          actionTitle: FileViewerStrings.openInAppTitle(for: resolution),
          action: onOpenInDefaultApp,
          onDismiss: onDismissFindNotice
        )
      }
    }
  }
}

/// Shared Viewer 3 fallback message view used by both `FileViewerPane` and `NativeFileTabView`.
struct FileViewerMessageView: View {
  let resolution: FileViewerResolution
  let surface: FileViewerSurface
  let iconURL: URL
  let maxDescriptionWidth: CGFloat
  let onOpenInDefaultApp: () -> Void
  let onShowInFinder: () -> Void
  let onOpenAsTab: (() -> Void)?

  init(
    resolution: FileViewerResolution,
    surface: FileViewerSurface,
    iconURL: URL? = nil,
    maxDescriptionWidth: CGFloat = 360,
    onOpenInDefaultApp: @escaping () -> Void,
    onShowInFinder: @escaping () -> Void,
    onOpenAsTab: (() -> Void)? = nil
  ) {
    self.resolution = resolution
    self.surface = surface
    self.iconURL = iconURL ?? resolution.url
    self.maxDescriptionWidth = maxDescriptionWidth
    self.onOpenInDefaultApp = onOpenInDefaultApp
    self.onShowInFinder = onShowInFinder
    self.onOpenAsTab = onOpenAsTab
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 14) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: iconURL.path))
          .resizable()
          .scaledToFit()
          .frame(width: 56, height: 56)
          .accessibilityHidden(true)

        VStack(spacing: 6) {
          Text(FileViewerStrings.messageTitle(for: resolution))
            .font(.system(size: 15, weight: .semibold))
            .multilineTextAlignment(.center)
          Text(FileViewerStrings.messageDescription(for: resolution, surface: surface))
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: maxDescriptionWidth)
        }

        HStack(spacing: 10) {
          switch resolution.engine {
          case .message(.missing):
            Button(PanelsL10n.string("Show in Finder"), action: onShowInFinder)
              .buttonStyle(.borderedProminent)
          case .message(.activeWebDocument) where onOpenAsTab != nil:
            Button(PanelsL10n.string("Open as tab")) {
              onOpenAsTab?()
            }
            .buttonStyle(.borderedProminent)
            Button(action: onOpenInDefaultApp) {
              Text(FileViewerStrings.openInAppTitle(for: resolution))
                .foregroundStyle(.primary)
            }
            .buttonStyle(.bordered)
            .tint(nil)
          default:
            Button(FileViewerStrings.openInAppTitle(for: resolution), action: onOpenInDefaultApp)
              .buttonStyle(.borderedProminent)
            Button(action: onShowInFinder) {
              Text(PanelsL10n.string("Show in Finder"))
                .foregroundStyle(.primary)
            }
            .buttonStyle(.bordered)
            .tint(nil)
          }
        }
      }
      .padding(28)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .scrollIndicators(.never)
  }
}
