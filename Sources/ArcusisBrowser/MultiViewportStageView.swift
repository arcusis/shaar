// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The host supplies a stable model for the inspected tab and replaces it when the target changes.
struct MultiViewportStageView: View {
  let model: DeveloperViewportModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    stage.id(ObjectIdentifier(model))
  }

  private var stage: some View {
    VStack(spacing: 10) {
      MultiViewportToolbar(model: model)
      if model.failed {
        HStack {
          Text(InspectorToolsL10n.string("Could not update the viewports."))
          Button(InspectorToolsL10n.string("Restart previews")) { model.start(model.matrix) }
        }
      }
      if model.matrix != .responsive {
        // Engine 73 accepts only device metrics on ADD and has no per-child media or locale action.
        Text(
          InspectorToolsL10n.string(
            "This engine applies appearance and direction to preview controls only.")
        )
        .font(.callout).foregroundStyle(.secondary)
      }
      GeometryReader { proxy in
        let count = CGFloat(max(1, model.viewports.count))
        let width = max(210, (proxy.size.width - 12 * (count - 1)) / count)
        ScrollView(.horizontal) {
          HStack(alignment: .top, spacing: 12) {
            ForEach(model.viewports) { pane in
              ViewportPane(model: model, pane: pane)
                .frame(width: width, height: proxy.size.height)
            }
          }
        }
      }
    }
    .padding(10)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.viewports.map(\.id))
    .onAppear { if model.viewports.isEmpty { model.start(model.matrix) } }
    .onDisappear { model.close() }
    .task {
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: .milliseconds(600))
        } catch { return }
        model.refresh()
      }
    }
  }
}

private struct ViewportPane: View {
  let model: DeveloperViewportModel
  let pane: DeveloperViewport
  @Environment(\.layoutDirection) private var direction
  @Environment(\.colorScheme) private var scheme

  private var title: String {
    switch pane.variant {
    case .standard: pane.device.title
    case .light: InspectorToolsL10n.string("Light")
    case .dark: InspectorToolsL10n.string("Dark")
    case .english: "LTR · en"
    case .hebrew: "RTL · he"
    }
  }

  private var accessibleTitle: String {
    switch pane.variant {
    case .english: InspectorToolsL10n.string("English, left to right")
    case .hebrew: InspectorToolsL10n.string("Hebrew, right to left")
    default: title
    }
  }

  private func paneString(_ key: String) -> String {
    let language: BrowserLanguage
    switch pane.variant {
    case .english: language = .english
    case .hebrew: language = .hebrew
    default: language = .currentLaunchLanguage
    }
    return BrowserLocalization.string(key, table: "InspectorTools", language: language)
  }

  private var dimensions: String { "\(Int(pane.size.width)) × \(Int(pane.size.height))" }

  var body: some View {
    VStack(spacing: 8) {
      HStack {
        Text(verbatim: title).fontWeight(.medium).accessibilityLabel(accessibleTitle)
          .environment(\.layoutDirection, .leftToRight)
        Spacer(minLength: 0)
        Text(verbatim: dimensions).monospacedDigit()
          .environment(\.layoutDirection, .leftToRight)
      }
      HStack {
        control("Rotate viewport", "rotate.right") { model.rotate(pane.id) }
        if pane.defaultInsets != ViewportInsets() {
          let enabled = pane.insets != ViewportInsets()
          control(enabled ? "Disable safe area" : "Enable safe area", "inset.filled.rectangle") {
            model.safeArea(pane.id, insets: enabled ? ViewportInsets() : pane.defaultInsets)
          }
        }
        Spacer()
        control("Scroll up", "arrow.up") { model.scroll(pane.id, deltaX: 0, deltaY: -300) }
        control("Scroll down", "arrow.down") { model.scroll(pane.id, deltaX: 0, deltaY: 300) }
        control("Remove viewport", "minus.circle") { model.remove(pane.id) }
          .disabled(!model.canRemove)
      }
      .controlSize(.small)
      .disabled(model.busy)
      if let image = pane.image, !pane.frameFailed {
        Image(nsImage: image)
          .resizable()
          .aspectRatio(pane.size, contentMode: .fit)
          .overlay { ViewportInput(model: model, id: pane.id) }
          .environment(\.layoutDirection, .leftToRight)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(accessibleTitle)
          .accessibilityValue(pane.url ?? dimensions)
          .accessibilityAction(
            named: Text(paneString("Click center in all viewports"))
          ) {
            model.click(pane.id, at: CGPoint(x: 0.5, y: 0.5), in: CGSize(width: 1, height: 1))
          }
      } else {
        Text(
          paneString(pane.frameFailed ? "Preview unavailable" : "Loading preview…")
        )
        .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .font(.caption)
    .padding(8)
    .background(.background, in: .rect(cornerRadius: 10))
    .environment(
      \.colorScheme, pane.variant == .dark ? .dark : pane.variant == .light ? .light : scheme
    )
    .environment(
      \.layoutDirection,
      pane.variant == .english ? .leftToRight : pane.variant == .hebrew ? .rightToLeft : direction
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel(accessibleTitle)
  }

  private func control(_ key: String, _ symbol: String, action: @escaping () -> Void) -> some View {
    let label = paneString(key)
    return Button(action: action) { Label(label, systemImage: symbol) }
      .labelStyle(.iconOnly)
      .help(label)
  }
}

/// Only the fitted image receives input. Its physical top-left is the origin even in Hebrew.
private struct ViewportInput: NSViewRepresentable {
  let model: DeveloperViewportModel
  let id: Int

  func makeNSView(context: Context) -> Surface { Surface() }

  func updateNSView(_ view: Surface, context: Context) {
    view.input = self
  }

  final class Surface: NSView {
    var input: ViewportInput?
    override var isFlipped: Bool { true }

    override func mouseDown(with event: NSEvent) {
      guard let input else { return }
      input.model.click(input.id, at: convert(event.locationInWindow, from: nil), in: bounds.size)
    }

    override func scrollWheel(with event: NSEvent) {
      guard let input else { return }
      let scale: CGFloat = event.hasPreciseScrollingDeltas ? -1 : -40
      func delta(_ value: CGFloat) -> Int {
        Int(max(-2000, min(2000, (scale * value).rounded())))
      }
      input.model.scroll(
        input.id, deltaX: delta(event.scrollingDeltaX), deltaY: delta(event.scrollingDeltaY))
    }
  }
}
