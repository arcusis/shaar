// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Quartz
import SwiftUI

/// Minimal mount wrapper used in `BrowserWindow` between the Library drawer and the page card.
/// Wraps `FileViewerPane` inside a dedicated AppKit container `NSView` so `controller.hostView`
/// encloses all embedded Chromium, `QLPreviewView`, and SwiftUI responders for `firstResponder`
/// containment checks, while forwarding SwiftUI environment values (`layoutDirection`, `locale`,
/// `colorScheme`, and Space tint).
struct FileViewerPaneHost: View {
  let engine: BrowserEngine
  let width: CGFloat
  @Environment(\.layoutDirection) private var layoutDirection
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let spaceTint = engine.store?.session.selectedSpace.themeColor
    FileViewerPaneContainer(
      controller: engine.fileViewerPane,
      paneWidth: width,
      layoutDirection: layoutDirection,
      locale: locale,
      colorScheme: colorScheme,
      tintColor: spaceTint
    )
    .frame(width: width)
  }
}

private struct FileViewerPaneContainer: NSViewRepresentable {
  let controller: FileViewerPaneController
  let paneWidth: CGFloat
  let layoutDirection: LayoutDirection
  let locale: Locale
  let colorScheme: ColorScheme
  let tintColor: Color?

  func makeNSView(context: Context) -> FileViewerPaneHostView {
    let container = FileViewerPaneHostView(
      controller: controller,
      paneWidth: paneWidth,
      layoutDirection: layoutDirection,
      locale: locale,
      colorScheme: colorScheme,
      tintColor: tintColor
    )
    controller.hostView = container
    return container
  }

  func updateNSView(_ container: FileViewerPaneHostView, context: Context) {
    controller.hostView = container
    container.update(
      controller: controller,
      paneWidth: paneWidth,
      layoutDirection: layoutDirection,
      locale: locale,
      colorScheme: colorScheme,
      tintColor: tintColor
    )
  }

  static func dismantleNSView(_ container: FileViewerPaneHostView, coordinator: ()) {
    container.teardown()
  }
}

private final class FileViewerPaneHostView: NSView {
  private weak var controller: FileViewerPaneController?
  private let hostingView: NSHostingView<AnyView>

  init(
    controller: FileViewerPaneController,
    paneWidth: CGFloat,
    layoutDirection: LayoutDirection,
    locale: Locale,
    colorScheme: ColorScheme,
    tintColor: Color?
  ) {
    self.controller = controller
    self.hostingView = NSHostingView(
      rootView: Self.makeRootView(
        controller: controller,
        paneWidth: paneWidth,
        layoutDirection: layoutDirection,
        locale: locale,
        colorScheme: colorScheme,
        tintColor: tintColor
      )
    )
    super.init(frame: .zero)
    applyLayoutDirection(layoutDirection)
    hostingView.frame = bounds
    hostingView.autoresizingMask = [.width, .height]
    addSubview(hostingView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func update(
    controller: FileViewerPaneController,
    paneWidth: CGFloat,
    layoutDirection: LayoutDirection,
    locale: Locale,
    colorScheme: ColorScheme,
    tintColor: Color?
  ) {
    self.controller = controller
    applyLayoutDirection(layoutDirection)
    hostingView.rootView = Self.makeRootView(
      controller: controller,
      paneWidth: paneWidth,
      layoutDirection: layoutDirection,
      locale: locale,
      colorScheme: colorScheme,
      tintColor: tintColor
    )
  }

  private func applyLayoutDirection(_ direction: LayoutDirection) {
    let appKitDirection: NSUserInterfaceLayoutDirection =
      direction == .rightToLeft ? .rightToLeft : .leftToRight
    if userInterfaceLayoutDirection != appKitDirection {
      userInterfaceLayoutDirection = appKitDirection
    }
    if hostingView.userInterfaceLayoutDirection != appKitDirection {
      hostingView.userInterfaceLayoutDirection = appKitDirection
    }
  }

  private static func makeRootView(
    controller: FileViewerPaneController,
    paneWidth: CGFloat,
    layoutDirection: LayoutDirection,
    locale: Locale,
    colorScheme: ColorScheme,
    tintColor: Color?
  ) -> AnyView {
    let base = FileViewerPane(controller: controller, paneWidth: paneWidth)
      .environment(\.layoutDirection, layoutDirection)
      .environment(\.locale, locale)
      .environment(\.colorScheme, colorScheme)
    if let tintColor {
      return AnyView(base.tint(tintColor))
    }
    return AnyView(base)
  }

  func teardown() {
    if controller?.hostView === self {
      controller?.hostView = nil
    }
  }

  override func layout() {
    super.layout()
    hostingView.frame = bounds
  }
}

/// Variant A Library File Viewer Pane: sits between Library and the narrowed page card, with one
/// pair of prev/next arrows in the bottom bar and a draggable trailing resize handle.
struct FileViewerPane: View {
  @Bindable var controller: FileViewerPaneController
  var paneWidth: CGFloat = FileViewerPaneLayout.defaultWidth
  @Environment(\.layoutDirection) private var layoutDirection
  @Environment(\.colorScheme) private var colorScheme
  @FocusState private var isPaneFocused: Bool
  @State private var dragStartWidth: CGFloat?
  @State private var shareTrigger: UInt64 = 0

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        headerBar
        Divider().opacity(0.45)
        banners
        viewerContent
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        Divider().opacity(0.45)
        bottomBar
      }
      .background(Color(nsColor: .textBackgroundColor))
      .clipShape(RoundedRectangle(cornerRadius: BrowserChromeLayout.pageCardRadius))
      .overlay(
        RoundedRectangle(cornerRadius: BrowserChromeLayout.pageCardRadius)
          .strokeBorder(
            colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
          )
          .allowsHitTesting(false)
      )
      .padding(.top, BrowserChromeLayout.pageCardInset)
      .padding(.bottom, BrowserChromeLayout.pageCardInset)
      .padding(.leading, BrowserChromeLayout.pageCardInset)

      resizeHandle
    }
    .focusable()
    .focused($isPaneFocused)
    .focusEffectDisabled()
    .onAppear {
      isPaneFocused = true
    }
    .onChange(of: controller.focusRequestCount) { _, _ in
      isPaneFocused = true
    }
    .onKeyPress(.upArrow) {
      controller.step(-1) ? .handled : .ignored
    }
    .onKeyPress(.downArrow) {
      controller.step(1) ? .handled : .ignored
    }
    .onKeyPress(.leftArrow) {
      let delta = layoutDirection == .rightToLeft ? 1 : -1
      return controller.step(delta) ? .handled : .ignored
    }
    .onKeyPress(.rightArrow) {
      let delta = layoutDirection == .rightToLeft ? -1 : 1
      return controller.step(delta) ? .handled : .ignored
    }
    .onKeyPress(.escape) {
      if controller.isPreviewFullscreen {
        controller.exitPreviewFullscreen()
      } else {
        controller.close()
      }
      return .handled
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(PanelsL10n.string("File viewer"))
  }

  // MARK: - Header

  private var headerBar: some View {
    HStack(spacing: 10) {
      if let item = controller.currentItem {
        if paneWidth >= 380 {
          Image(nsImage: fileIcon(for: item))
            .resizable()
            .scaledToFit()
            .frame(width: 24, height: 24)
            .padding(4)
            .background(
              Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7)
            )
            .accessibilityHidden(true)
        }

        VStack(alignment: .leading, spacing: 1) {
          Text(item.filename)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.middle)
          metadataSubtitleView(for: item)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(1)
      } else {
        Spacer()
      }

      HStack(spacing: 4) {
        if controller.canOpenCurrentAsTab {
          headerIconButton(
            symbol: "arrow.up.right.square",
            help: PanelsL10n.string("Open as tab"),
            action: { _ = controller.openCurrentAsTab() }
          )
        }
        headerIconButton(
          symbol: "folder",
          help: PanelsL10n.string("Show in Finder"),
          action: { controller.showCurrentInFinder() }
        )
        if let url = controller.state.resolution?.url ?? controller.currentItem?.url {
          headerIconButton(
            symbol: "square.and.arrow.up",
            help: PanelsL10n.string("Share"),
            action: { shareTrigger &+= 1 }
          )
          .background(
            FileViewerShareAnchor(url: url, trigger: shareTrigger)
              .allowsHitTesting(false)
          )
        }
      }

      Rectangle()
        .fill(Color.primary.opacity(0.14))
        .frame(width: 1, height: 16)
        .padding(.horizontal, 2)

      headerIconButton(
        symbol: "xmark",
        help: PanelsL10n.string("Close preview"),
        action: { controller.close() }
      )
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .background(Color(nsColor: .windowBackgroundColor).opacity(0.65))
  }

  private func headerIconButton(
    symbol: String, help: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary)
        .frame(width: 28, height: 28)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        .contentShape(RoundedRectangle(cornerRadius: 7))
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel(help)
  }

  @ViewBuilder
  private func metadataSubtitleView(for item: FileViewerItem) -> some View {
    let variants = metadataSubtitleVariants(for: item)
    if !variants.isEmpty {
      ViewThatFits(in: .horizontal) {
        ForEach(variants, id: \.self) { text in
          Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
      }
    }
  }

  private func metadataSubtitleVariants(for item: FileViewerItem) -> [String] {
    let ext = item.url.pathExtension.uppercased()
    let sizeText: String? =
      if let size = controller.state.resolution?.byteCount ?? item.fileSize, size >= 0 {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
      } else {
        nil
      }
    let dateText = item.date.map { LibraryDownloadQuery.relativeDay($0) }

    var candidates: [[String]] = []
    let full = [ext.isEmpty ? nil : ext, sizeText, dateText].compactMap { $0 }
    if !full.isEmpty { candidates.append(full) }
    let medium = [ext.isEmpty ? nil : ext, sizeText].compactMap { $0 }
    if !medium.isEmpty { candidates.append(medium) }
    if !ext.isEmpty { candidates.append([ext]) }

    var seen = Set<String>()
    return candidates.map { $0.joined(separator: " · ") }.filter { seen.insert($0).inserted }
  }

  // MARK: - Banners

  @ViewBuilder
  private var banners: some View {
    if controller.isPreviewFullscreen {
      bannerRow(
        icon: "arrow.down.right.and.arrow.up.left",
        text: PanelsL10n.string("Preview is in full screen."),
        actionTitle: PanelsL10n.string("Exit Full Screen"),
        action: { controller.exitPreviewFullscreen() },
        onDismiss: nil
      )
    }
    if let resolution = controller.state.resolution, resolution.isCSVTruncatedPreview {
      bannerRow(
        icon: "doc.text.magnifyingglass",
        text: PanelsL10n.string("Only the first part is shown"),
        actionTitle: openInAppTitle(for: resolution),
        action: { controller.openCurrentInDefaultApp() },
        onDismiss: nil
      )
    }
    if controller.showFindUnavailableNotice {
      if case .quickLook(_, let resolution) = controller.state {
        bannerRow(
          icon: "magnifyingglass",
          text: PanelsL10n.string("Searching and copying are unavailable in this preview."),
          actionTitle: openInAppTitle(for: resolution),
          action: { controller.openCurrentInDefaultApp() },
          onDismiss: { controller.showFindUnavailableNotice = false }
        )
      } else if controller.canOpenCurrentAsTab {
        bannerRow(
          icon: "magnifyingglass",
          text: PanelsL10n.string("Open as tab to search in this file."),
          actionTitle: PanelsL10n.string("Open as tab"),
          action: { _ = controller.openCurrentAsTab() },
          onDismiss: { controller.showFindUnavailableNotice = false }
        )
      } else if let resolution = controller.state.resolution {
        bannerRow(
          icon: "magnifyingglass",
          text: PanelsL10n.string("Searching and copying are unavailable in this preview."),
          actionTitle: openInAppTitle(for: resolution),
          action: { controller.openCurrentInDefaultApp() },
          onDismiss: { controller.showFindUnavailableNotice = false }
        )
      }
    }
  }

  private func bannerRow(
    icon: String,
    text: String,
    actionTitle: String,
    action: @escaping () -> Void,
    onDismiss: (() -> Void)?
  ) -> some View {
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
      secondaryBorderedButton(actionTitle, controlSize: .small, action: action)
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

  private func secondaryBorderedButton(
    _ title: String, controlSize: ControlSize = .regular, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Text(title)
        .foregroundStyle(.primary)
    }
    .buttonStyle(.bordered)
    .tint(nil)
    .controlSize(controlSize)
  }

  // MARK: - Viewer Content

  @ViewBuilder
  private var viewerContent: some View {
    switch controller.state {
    case .idle, .loading:
      VStack {
        ProgressView()
          .controlSize(.regular)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

    case .chromium(_, let tabID, _):
      FileViewerChromiumView(controller: controller, tabID: tabID)
        .id(tabID)

    case .quickLook(_, let resolution):
      FileViewerQuickLookView(url: resolution.url)
        .id(resolution.url)

    case .plainText(_, let text, _):
      plainTextView(text)

    case .message(let item, let resolution):
      messageView(item: item, resolution: resolution)

    case .crashed(let item, let resolution, _, _):
      crashedView(item: item, resolution: resolution)
    }
  }

  private func plainTextView(_ text: String) -> some View {
    ScrollView([.vertical, .horizontal]) {
      Text(text)
        .font(.system(size: 12, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }
    .scrollIndicators(.automatic)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func messageView(item: FileViewerItem, resolution: FileViewerResolution) -> some View {
    ScrollView {
      VStack(spacing: 14) {
        Image(nsImage: fileIcon(for: item))
          .resizable()
          .scaledToFit()
          .frame(width: 56, height: 56)
          .accessibilityHidden(true)

        VStack(spacing: 6) {
          Text(messageTitle(for: resolution))
            .font(.system(size: 15, weight: .semibold))
            .multilineTextAlignment(.center)
          Text(messageDescription(for: resolution))
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 320)
        }

        HStack(spacing: 10) {
          switch resolution.engine {
          case .message(.missing):
            Button(PanelsL10n.string("Show in Finder")) {
              controller.showCurrentInFinder()
            }
            .buttonStyle(.borderedProminent)
          case .message(.activeWebDocument):
            Button(PanelsL10n.string("Open as tab")) {
              _ = controller.openCurrentAsTab()
            }
            .buttonStyle(.borderedProminent)
            secondaryBorderedButton(openInAppTitle(for: resolution)) {
              controller.openCurrentInDefaultApp()
            }
          default:
            Button(openInAppTitle(for: resolution)) {
              controller.openCurrentInDefaultApp()
            }
            .buttonStyle(.borderedProminent)
            secondaryBorderedButton(PanelsL10n.string("Show in Finder")) {
              controller.showCurrentInFinder()
            }
          }
        }
      }
      .padding(28)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .scrollIndicators(.never)
  }

  private func crashedView(item: FileViewerItem, resolution: FileViewerResolution) -> some View {
    ScrollView {
      VStack(spacing: 14) {
        Image(systemName: "exclamationmark.triangle")
          .font(.system(size: 36, weight: .regular))
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)

        VStack(spacing: 6) {
          Text(PanelsL10n.string("Preview stopped unexpectedly"))
            .font(.system(size: 15, weight: .semibold))
            .multilineTextAlignment(.center)
          Text(
            PanelsL10n.format(
              "Could not keep %@ open in the preview pane.", .string(item.filename))
          )
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 320)
        }

        HStack(spacing: 10) {
          Button(PanelsL10n.string("Retry")) {
            controller.retryCurrentFile()
          }
          .buttonStyle(.borderedProminent)
          secondaryBorderedButton(openInAppTitle(for: resolution)) {
            controller.openCurrentInDefaultApp()
          }
        }
      }
      .padding(28)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .scrollIndicators(.never)
  }

  // MARK: - Bottom Bar (ONE pair of prev/next arrows)

  private var bottomBar: some View {
    HStack(spacing: 10) {
      HStack(spacing: 2) {
        Button {
          _ = controller.step(-1)
        } label: {
          Image(systemName: "chevron.up")
            .font(.system(size: 12, weight: .medium))
            .frame(width: 26, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!controller.canGoPrevious)
        .help(PanelsL10n.string("Previous file"))
        .accessibilityLabel(PanelsL10n.string("Previous file"))

        Button {
          _ = controller.step(1)
        } label: {
          Image(systemName: "chevron.down")
            .font(.system(size: 12, weight: .medium))
            .frame(width: 26, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!controller.canGoNext)
        .help(PanelsL10n.string("Next file"))
        .accessibilityLabel(PanelsL10n.string("Next file"))
      }
      .padding(2)
      .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))

      if !controller.items.isEmpty {
        Text(
          PanelsL10n.format(
            "%d of %d", .integer(controller.currentIndex + 1), .integer(controller.items.count))
        )
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(.secondary)
      }

      Spacer()

      if case .quickLook(_, let resolution) = controller.state, resolution.isOfficeOrIWork {
        secondaryBorderedButton(openInAppTitle(for: resolution), controlSize: .small) {
          controller.openCurrentInDefaultApp()
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(Color(nsColor: .windowBackgroundColor).opacity(0.65))
  }

  // MARK: - Resize Handle

  private var resizeHandle: some View {
    Rectangle()
      .fill(Color.clear)
      .frame(width: 8)
      .contentShape(Rectangle())
      .overlay {
        Capsule()
          .fill(Color.primary.opacity(0.18))
          .frame(width: 3, height: 32)
      }
      .onHover { hovering in
        if hovering {
          NSCursor.resizeLeftRight.push()
        } else {
          NSCursor.pop()
        }
      }
      .gesture(
        DragGesture(minimumDistance: 1)
          .onChanged { value in
            let start = dragStartWidth ?? controller.preferredWidth
            if dragStartWidth == nil { dragStartWidth = start }
            let delta =
              layoutDirection == .rightToLeft ? -value.translation.width : value.translation.width
            let next = start + delta
            controller.preferredWidth = min(
              FileViewerPaneLayout.maxWidth, max(FileViewerPaneLayout.minWidth, next))
          }
          .onEnded { _ in
            dragStartWidth = nil
          }
      )
      .accessibilityLabel(PanelsL10n.string("Resize file viewer"))
  }

  // MARK: - Formatting Helpers

  private func fileIcon(for item: FileViewerItem) -> NSImage {
    NSWorkspace.shared.icon(forFile: item.url.path)
  }

  private func openInAppTitle(for resolution: FileViewerResolution) -> String {
    if let appName = resolution.defaultAppName, !appName.isEmpty {
      return PanelsL10n.format("Open in %@", .string(appName))
    }
    return PanelsL10n.string("Open in default app")
  }

  private func messageTitle(for resolution: FileViewerResolution) -> String {
    switch resolution.engine {
    case .message(.activeWebDocument):
      return PanelsL10n.string("Open HTML file as a tab")
    case .message(.missing):
      return PanelsL10n.string("File not found")
    case .message(.unreadable):
      return PanelsL10n.string("Cannot read this file")
    case .message(.tooLarge):
      return PanelsL10n.string("File is too large to preview")
    case .message(.unsupported), .chromium, .quickLook, .plainText:
      return PanelsL10n.string("Preview unavailable")
    }
  }

  private func messageDescription(for resolution: FileViewerResolution) -> String {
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
    case .message(.unsupported), .chromium, .quickLook, .plainText:
      return PanelsL10n.string(
        "Shaar cannot show this file type in the preview pane. Open it in its own app instead.")
    }
  }
}

// MARK: - Viewer 1: Ephemeral Chromium NSView Host

private struct FileViewerChromiumView: NSViewRepresentable {
  let controller: FileViewerPaneController
  let tabID: UUID

  func makeNSView(context: Context) -> FileViewerChromiumContainerView {
    FileViewerChromiumContainerView()
  }

  func updateNSView(_ container: FileViewerChromiumContainerView, context: Context) {
    let pageView = controller.chromiumPreviewView(for: tabID)
    container.mount(pageView)
  }

  static func dismantleNSView(_ container: FileViewerChromiumContainerView, coordinator: ()) {
    container.unmount()
  }
}

private final class FileViewerChromiumContainerView: NSView {
  private weak var mountedView: NSView?

  func mount(_ view: NSView?) {
    guard mountedView !== view else { return }
    unmount()
    guard let view else { return }
    view.removeFromSuperview()
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    addSubview(view)
    mountedView = view
  }

  func unmount() {
    if let mountedView, mountedView.superview === self {
      mountedView.removeFromSuperview()
    }
    mountedView = nil
  }

  override func layout() {
    super.layout()
    mountedView?.frame = bounds
  }
}

// MARK: - Viewer 2: Quick Look Preview (autostarts = false)

struct FileViewerQuickLookView: NSViewRepresentable {
  let url: URL

  func makeNSView(context: Context) -> QLPreviewView {
    let preview = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
    preview.autostarts = false
    preview.shouldCloseWithWindow = false
    preview.previewItem = url as NSURL
    return preview
  }

  func updateNSView(_ preview: QLPreviewView, context: Context) {
    preview.autostarts = false
    let target = url as NSURL
    if preview.previewItem?.previewItemURL != url {
      preview.previewItem = target
    }
  }

  static func dismantleNSView(_ preview: QLPreviewView, coordinator: ()) {
    preview.previewItem = nil
    preview.close()
  }
}

// MARK: - Share Anchor (NSSharingServicePicker)

private struct FileViewerShareAnchor: NSViewRepresentable {
  let url: URL
  let trigger: UInt64

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    view.isHidden = false
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {
    guard context.coordinator.lastTrigger != trigger else { return }
    context.coordinator.lastTrigger = trigger
    guard trigger > 0, view.window != nil else { return }
    let picker = NSSharingServicePicker(items: [url])
    picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
  }

  func makeCoordinator() -> Coordinator { Coordinator(lastTrigger: trigger) }

  @MainActor
  final class Coordinator {
    var lastTrigger: UInt64

    init(lastTrigger: UInt64) { self.lastTrigger = lastTrigger }
  }
}
