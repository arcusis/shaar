// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct LocalhostErrorPill: View {
  let state: LocalhostErrorPillState
  let reduceMotion: Bool
  var language: BrowserLanguage = .currentLaunchLanguage
  var inspector: () -> InspectorModel? = { nil }
  @Environment(\.pageFloatingOverlayAnchor) private var overlayAnchor
  @State private var showing = false
  @State private var lastDismissedUptime: TimeInterval = -.greatestFiniteMagnitude

  static let reopenDebounceInterval: TimeInterval = 0.2

  static func shouldOpenAfterTransientDismiss(
    now: TimeInterval, lastDismissedUptime: TimeInterval
  ) -> Bool {
    now - lastDismissedUptime >= reopenDebounceInterval
  }

  var body: some View {
    Group {
      if state.count > 0 {
        HStack(spacing: 4) {
          Button {
            if showing {
              showing = false
            } else if Self.shouldOpenAfterTransientDismiss(
              now: ProcessInfo.processInfo.systemUptime,
              lastDismissedUptime: lastDismissedUptime)
            {
              showing = true
            }
          } label: {
            Label {
              Text(verbatim: String(state.count)).monospacedDigit()
            } icon: {
              Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.caption.weight(.medium))
            .padding(.leading, 10).frame(minHeight: 24).contentShape(Rectangle())
          }
          .accessibilityLabel(
            BrowserLocalization.format(
              "Local errors: %d", table: "Panels",
              language: language, arguments: [.integer(state.count)])
          )
          .background(
            LocalhostIssuesPopoverAnchor(
              isPresented: $showing,
              reduceMotion: reduceMotion,
              parentAnchorReference: overlayAnchor,
              onDidClose: { lastDismissedUptime = ProcessInfo.processInfo.systemUptime }
            ) {
              LocalhostIssuesView(state: state, inspector: inspector, showing: $showing)
                .buttonStyle(.automatic)
                .shellLocalization()
            }
          )
          Button(action: state.dismiss) {
            Image(systemName: "xmark")
              .font(.caption.weight(.semibold))
              .frame(width: 24, height: 24)
              .contentShape(Circle())
          }
          .accessibilityLabel(
            PanelsL10n.string("Dismiss local development errors", language: language)
          )
          .help(PanelsL10n.string("Dismiss local development errors", language: language))
        }
        .buttonStyle(.plain)
        .padding(4)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.primary.opacity(0.12)) }
        .transition(reduceMotion ? .identity : .opacity)
        .onChange(of: ObjectIdentifier(state)) { showing = false }
        .onChange(of: state.count) { if state.count == 0 { showing = false } }
        .onDisappear { showing = false }
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: state.count > 0)
  }
}

/// Presents `LocalhostIssuesView` via AppKit `NSPopover` anchored to the pill button.
///
/// On macOS 26, SwiftUI popover presentation fails to open from floating overlays above
/// `ChromiumPage` even when clicks reach the button. Using a native `NSPopover` anchored to an
/// invisible hit-test-transparent `NSView` inside the pill button presents reliably on both
/// macOS 26 and macOS 27.
struct LocalhostIssuesPopoverAnchor<Content: View>: NSViewRepresentable {
  @Binding var isPresented: Bool
  let reduceMotion: Bool
  var parentAnchorReference: PageFloatingOverlayAnchorReference? = nil
  var onDidClose: () -> Void = {}
  @ViewBuilder let content: () -> Content

  func makeCoordinator() -> LocalhostIssuesPopoverCoordinator<Content> {
    LocalhostIssuesPopoverCoordinator(
      setPresented: { isPresented = $0 },
      onDidClose: onDidClose
    )
  }

  func makeNSView(context: Context) -> LocalhostIssuesPopoverAnchorView {
    let view = LocalhostIssuesPopoverAnchorView()
    context.coordinator.anchorView = view
    context.coordinator.parentAnchorReference = parentAnchorReference
    return view
  }

  func updateNSView(_ nsView: LocalhostIssuesPopoverAnchorView, context: Context) {
    context.coordinator.anchorView = nsView
    context.coordinator.parentAnchorReference = parentAnchorReference
    context.coordinator.setPresented = { isPresented = $0 }
    context.coordinator.onDidClose = onDidClose
    context.coordinator.sync(
      isPresented: isPresented,
      reduceMotion: reduceMotion,
      content: content()
    )
  }

  static func dismantleNSView(
    _ nsView: LocalhostIssuesPopoverAnchorView,
    coordinator: LocalhostIssuesPopoverCoordinator<Content>
  ) {
    coordinator.closeImmediately()
    coordinator.anchorView = nil
  }
}

@MainActor
final class LocalhostIssuesPopoverAnchorView: NSView {
  override var isOpaque: Bool { false }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class LocalhostIssuesPopoverCoordinator<Content: View>: NSObject, NSPopoverDelegate {
  typealias ShowHandler = @MainActor (NSPopover, NSRect, NSView, NSRectEdge) -> Void
  typealias CloseHandler = @MainActor (NSPopover) -> Void

  weak var anchorView: NSView?
  var parentAnchorReference: PageFloatingOverlayAnchorReference?
  var setPresented: (Bool) -> Void
  var onDidClose: () -> Void

  private let showHandler: ShowHandler
  private let closeHandler: CloseHandler
  private(set) var popover: NSPopover?
  private(set) var hostingController: NSHostingController<Content>?
  private(set) var isShowingPopover = false
  private var wantsPresented = false
  private var pendingShow = false

  init(
    setPresented: @escaping (Bool) -> Void,
    onDidClose: @escaping () -> Void = {},
    showHandler: @escaping ShowHandler = { popover, rect, view, edge in
      popover.show(relativeTo: rect, of: view, preferredEdge: edge)
    },
    closeHandler: @escaping CloseHandler = { popover in
      popover.performClose(nil)
    }
  ) {
    self.setPresented = setPresented
    self.onDidClose = onDidClose
    self.showHandler = showHandler
    self.closeHandler = closeHandler
    super.init()
  }

  func sync(isPresented: Bool, reduceMotion: Bool, content: Content, asyncShow: Bool = true) {
    wantsPresented = isPresented
    if isPresented {
      if let hostingController {
        hostingController.rootView = content
      } else {
        let controller = NSHostingController(rootView: content)
        controller.sizingOptions = .preferredContentSize
        hostingController = controller
      }
      if isShowingPopover {
        popover?.animates = !reduceMotion
        return
      }
      if asyncShow {
        guard !pendingShow else { return }
        pendingShow = true
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          self.pendingShow = false
          self.presentIfNeeded(reduceMotion: reduceMotion)
        }
      } else {
        pendingShow = false
        presentIfNeeded(reduceMotion: reduceMotion)
      }
    } else if isShowingPopover, let popover {
      isShowingPopover = false
      closeHandler(popover)
    }
  }

  func closeImmediately() {
    wantsPresented = false
    pendingShow = false
    if let popover {
      if isShowingPopover || popover.isShown {
        isShowingPopover = false
        closeHandler(popover)
      }
      popover.delegate = nil
      self.popover = nil
    }
    hostingController = nil
  }

  func resolvedPresentationTarget() -> (rect: NSRect, view: NSView)? {
    guard let view = anchorView, let sourceWindow = view.window, !view.bounds.isEmpty else {
      return nil
    }
    if let parentAnchor = parentAnchorReference?.view,
      let parentWindow = parentAnchor.window,
      parentWindow !== sourceWindow
    {
      let rectInSource = view.convert(view.bounds, to: nil)
      let rectOnScreen = sourceWindow.convertToScreen(rectInSource)
      let rectInParentWindow = parentWindow.convertFromScreen(rectOnScreen)
      let rectInParentAnchor = parentAnchor.convert(rectInParentWindow, from: nil)
      if !rectInParentAnchor.isEmpty {
        return (rectInParentAnchor, parentAnchor)
      }
    }
    return (view.bounds, view)
  }

  private func presentIfNeeded(reduceMotion: Bool) {
    guard wantsPresented, !isShowingPopover,
      let target = resolvedPresentationTarget(),
      let hostingController
    else { return }
    let popover = self.popover ?? NSPopover()
    popover.behavior = .transient
    popover.animates = !reduceMotion
    popover.delegate = self
    popover.contentViewController = hostingController
    hostingController.view.layoutSubtreeIfNeeded()
    self.popover = popover
    isShowingPopover = true
    showHandler(popover, target.rect, target.view, .maxY)
  }

  func popoverDidClose(_ notification: Notification) {
    let wasShowing = isShowingPopover
    isShowingPopover = false
    wantsPresented = false
    onDidClose()
    if wasShowing {
      setPresented(false)
    }
  }
}

struct LocalhostIssuesView: View {
  let state: LocalhostErrorPillState
  let inspector: () -> InspectorModel?
  @Binding var showing: Bool

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(InspectorToolsL10n.string("Local issues")).font(.headline)
        Spacer()
        Button(InspectorToolsL10n.string("Clear"), action: clear)
      }.padding(12)
      Divider()
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(state.incidents.reversed()) { incident in
            incidentRow(incident)
            Divider()
          }
        }
      }.frame(maxHeight: 320)
      HStack {
        Button(InspectorToolsL10n.string("Open Console")) { open(.console) }
        Button(InspectorToolsL10n.string("Open Network")) { open(.network) }
      }.padding(12)
    }
    .frame(width: 340)
    .controlSize(.small)
  }

  private func incidentRow(_ incident: LocalhostErrorPillState.Incident) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Image(systemName: incident.kind == .request ? "network" : "exclamationmark.triangle")
          .foregroundStyle(incident.kind == .warning ? Color.orange : .red)
        Text(InspectorToolsL10n.plural("%d occurrences", count: incident.occurrences))
          .font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button(InspectorToolsL10n.string("Copy")) { inspector()?.copy(incident.details) }
      }
      Text(verbatim: InspectorDetailsL10n.ltr(incident.message))
        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        .environment(\.layoutDirection, .leftToRight)
      if let frame = incident.stack.first {
        InspectorSourceChip(source: frame.source, inspector: inspector)
      }
    }.padding(12)
  }

  func clear() {
    showing = false
    state.dismiss()
  }

  func open(_ tool: InspectorPageToolsModel.Tool) {
    showing = false
    inspector()?.openPageTool(tool)
  }
}
