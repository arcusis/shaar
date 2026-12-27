// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct VitalsCanvasHUD: View {
  let model: VitalsHUDModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State var expanded = false

  var body: some View {
    VStack(spacing: 6) {
      card
      if let failure = model.failure {
        Text(failure).font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private var card: some View {
    VStack(spacing: 6) {
      Button {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
      } label: {
        metrics
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        expanded
          ? InspectorToolsL10n.string("Collapse rendering diagnostics")
          : InspectorToolsL10n.string("Expand rendering diagnostics")
      )
      .accessibilityValue(model.reading.summary)
      if expanded { details }
    }
    .frame(width: 240)
    .vitalsGlass(expanded: expanded)
    .fixedSize()
  }

  private func color(_ metric: VitalsReading.Metric) -> Color {
    switch model.reading.quality(metric) {
    case .good: .green
    case .needsImprovement: .orange
    case .poor: .red
    case .unavailable: .secondary
    }
  }

  private var metrics: some View {
    HStack(spacing: 3) {
      ForEach(VitalsReading.Metric.allCases, id: \.self) { metric in
        VStack(spacing: 2) {
          HStack(spacing: 2) {
            Circle().fill(color(metric)).frame(width: 5, height: 5)
            Text(verbatim: "\(metric.rawValue) \(model.reading.display(metric))")
              .monospacedDigit()
          }
          .font(.system(size: 10, weight: .medium))
          .lineLimit(1).minimumScaleFactor(0.75)
          if expanded {
            VitalsSparklineCanvas(path: model.paths[metric]?.path ?? Path(), color: color(metric))
          }
        }
      }
      Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 8))
    }
    .environment(\.layoutDirection, .leftToRight)
    .padding(.horizontal, 8)
    .frame(width: 240, height: expanded ? 52 : 28)
    .contentShape(Rectangle())
  }

  private func counter(_ title: String, _ value: Int?) -> some View {
    HStack {
      Text(title).foregroundStyle(.secondary)
      Spacer()
      Text(verbatim: value.map(String.init) ?? "—")
        .monospacedDigit().environment(\.layoutDirection, .leftToRight)
    }.accessibilityElement(children: .combine)
  }

  private func control(_ title: String, isOn: Binding<Bool>) -> some View {
    HStack {
      Text(title).accessibilityHidden(true)
      Spacer(minLength: 4)
      Toggle(title, isOn: isOn).labelsHidden()
    }
  }

  private var details: some View {
    VStack(spacing: 6) {
      counter(InspectorToolsL10n.string("Long tasks"), model.reading.tasks)
      counter(InspectorToolsL10n.string("Layout shifts"), model.reading.shifts)
      counter(InspectorToolsL10n.string("DOM changes per second"), model.reading.mutations)
      Divider()
      ForEach(VitalsHUDModel.Overlay.allCases, id: \.self) { overlay in
        control(
          overlay.title,
          isOn: Binding(
            get: { model.overlays.contains(overlay) },
            set: { model.set(overlay, enabled: $0) }))
      }
      control(
        InspectorToolsL10n.string("Render-thrash heatmap"),
        isOn: Binding(get: { model.heatmap }, set: { model.setHeatmap($0) }))
      if model.heatmap {
        counter(InspectorToolsL10n.string("React commits"), model.reading.commits)
      }
    }
    .font(.system(size: 11))
    .toggleStyle(.switch).controlSize(.small)
    .padding(.horizontal, 14).padding(.bottom, 12)
  }
}

extension View {
  @ViewBuilder fileprivate func vitalsGlass(expanded: Bool) -> some View {
    let shape = expanded ? AnyShape(RoundedRectangle(cornerRadius: 18)) : AnyShape(Capsule())
    if #available(macOS 26, *) {
      glassEffect(.regular, in: shape)
    } else {
      background(.regularMaterial, in: shape)
    }
  }
}
