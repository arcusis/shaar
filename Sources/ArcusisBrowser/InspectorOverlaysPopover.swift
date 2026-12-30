// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorOverlayControls: View {
  let inspector: InspectorModel
  let model: InspectorOverlayModel
  var showTrigger = true
  @State private var presented = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      if showTrigger || model.busy
        || (inspector.details.coverage.recording && model.panel != .coverage)
      {
        HStack {
          if showTrigger {
            Button(
              InspectorDetailsL10n.string("Visual overlays"), systemImage: "square.2.layers.3d"
            ) {
              presented.toggle()
            }
            .buttonStyle(.glass)
            .popover(isPresented: $presented) {
              InspectorOverlaysPopover(inspector: inspector, model: model) { presented = false }
                .inspectorLocalization()
            }
          }
          if model.busy {
            ProgressView().accessibilityLabel(InspectorDetailsL10n.text("Reading details…"))
          }
          Spacer()
          if inspector.details.coverage.recording && model.panel != .coverage {
            Button(InspectorDetailsL10n.string("Recording"), systemImage: "record.circle") {
              Task { await model.toggle(.coverage) }
            }.foregroundStyle(.red)
          }
        }
      }
      if let failure = model.failure {
        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
      }
      ForEach(model.layers) { layer in
        HStack {
          Text(layer.kind.title).bold().accessibilityAddTraits(.isHeader)
          Spacer()
          Button {
            Task { await model.toggle(layer.kind) }
          } label: {
            Image(systemName: "xmark.circle")
          }
          .buttonStyle(.plain).disabled(model.busy)
          .accessibilityLabel(
            Text(InspectorDetailsL10n.string("Hide overlay") + " " + layer.kind.title))
        }
        if layer.kind == .distance {
          InspectorDetailsL10n.text("Hold Option over another element. Top, right, bottom, left.")
        } else if layer.rows.isEmpty {
          InspectorDetailsL10n.text("No matching elements.")
        }
        if layer.limited {
          InspectorDetailsL10n.text("Limited to 100 results from 5,000 elements.")
        }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(Array(layer.rows.enumerated()), id: \.offset) { _, row in
              VStack(alignment: .leading) {
                HStack {
                  Text(verbatim: row.selector).lineLimit(1).truncationMode(.middle).help(
                    row.selector)
                  Spacer()
                  Text(verbatim: row.detail).fixedSize()
                }
                .environment(\.layoutDirection, .leftToRight)
                .font(.system(size: 10, design: .monospaced))
                if row.trap == true {
                  Label(
                    InspectorDetailsL10n.string("Possible focus trap"),
                    systemImage: "exclamationmark.triangle")
                }
              }.accessibilityElement(children: .combine)
            }
          }
        }
        .frame(height: CGFloat(min(5, layer.rows.count)) * 24)
      }
    }
    .padding(12).font(.system(size: 11)).controlSize(.small)
    .transaction { if reduceMotion { $0.disablesAnimations = true } }
  }
}

struct InspectorOverlaysPopover: View {
  let inspector: InspectorModel
  let model: InspectorOverlayModel
  let dismiss: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(InspectorOverlayTool.allCases.enumerated()), id: \.element) { index, tool in
        if tool == .listeners { Divider() }
        let selected = model.enabled(tool)
        Button {
          dismiss()
          Task { await model.toggle(tool) }
        } label: {
          HStack {
            Image(systemName: tool.symbol).frame(width: 18)
            Text(tool.title)
            Spacer()
            if selected { Image(systemName: "checkmark") }
            Text(verbatim: String(index + 1)).monospacedDigit().foregroundStyle(.secondary)
              .environment(\.layoutDirection, .leftToRight)
          }.padding(6).contentShape(Rectangle())
        }
        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [])
        .buttonStyle(.plain)
        .disabled(
          model.busy || (!selected && tool.requiresLock && inspector.selection?.locked != true)
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
      if inspector.selection?.locked != true {
        InspectorDetailsL10n.text("Click an element to lock its details.").foregroundStyle(
          .secondary
        ).padding(6)
      }
    }
    .font(.system(size: 12)).padding(8).frame(width: 280)
    .glassEffect(.regular, in: .rect(cornerRadius: 16))
    .transaction { if reduceMotion { $0.disablesAnimations = true } }
  }
}
