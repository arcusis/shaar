// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Mount in the page tools' report pane. Only the expanded content owns a recording task.
struct EventScrubberView: View {
  let inspector: InspectorModel
  let developer: DeveloperPageModel
  @State private var expanded = false
  @State private var model = EventScrubberModel()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    DisclosureGroup(isExpanded: $expanded) {
      if expanded {
        EventTimeline(model: model, copy: inspector.copy)
          .task { await model.record(developer) }
          .onChange(of: developer.documentGeneration) { model.reset() }
          .onDisappear { model.reset() }
      }
    } label: {
      Label(
        InspectorDetailsL10n.string("Event scrubber and hydration"),
        systemImage: "timeline.selection"
      )
      .font(.system(size: 12, weight: .semibold))
    }
    .padding(12)
    .transaction { if reduceMotion { $0.animation = nil } }
  }
}

struct EventTimeline: View {
  @Bindable var model: EventScrubberModel
  let copy: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if model.unavailable {
        Text(InspectorToolsL10n.string("Page diagnostics are unavailable in this document."))
      }
      let events = model.events
      let slice = events.filter { model.window.contains($0.time) }
      timeline(events, count: slice.count)
      HStack {
        Picker(InspectorDetailsL10n.string("Slice duration"), selection: $model.tenSeconds) {
          Text(verbatim: "5 s").tag(false)
          Text(verbatim: "10 s").tag(true)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 106)
        Spacer()
        Button(InspectorDetailsL10n.string("Live")) { model.seek(model.now) }
          .disabled(model.now == model.cursor)
      }
      ForEach(Array(slice.suffix(6).enumerated()), id: \.offset) { _, event in
        HStack {
          Image(systemName: symbol(event.kind.lane)).foregroundStyle(color(event.kind))
            .accessibilityHidden(true)
          Text(InspectorDetailsL10n.string(event.kind.title))
          Spacer(minLength: 2)
          Text(verbatim: InspectorDetailsL10n.ltr(event.detail + "  " + stamp(event.time)))
            .monospacedDigit().environment(\.layoutDirection, .leftToRight)
        }.accessibilityElement(children: .combine)
      }
      Button {
        copy(model.markdown)
      } label: {
        Label(InspectorDetailsL10n.string("Export Slice to Agent"), systemImage: "doc.on.doc")
          .frame(maxWidth: .infinity)
      }.disabled(slice.isEmpty).buttonStyle(.borderedProminent)
      Text(InspectorDetailsL10n.string("Copies a redacted timeline without frames or page text."))
        .foregroundStyle(.secondary)
      Divider()
      SSRHydrationDiffView(model: model.hydration, copy: copy)
    }
    .padding(.top, 8).controlSize(.small).font(.system(size: 11))
  }

  private func stamp(_ time: Double) -> String { String(format: "%+.1f s", time - model.now) }

  private func timeline(_ events: [EventScrubberModel.Event], count: Int) -> some View {
    let lanes = EventScrubberModel.Lane.allCases
    let now = model.now
    let range = model.window
    let cursor = model.cursor
    let frames = model.frames
    return VStack(spacing: 3) {
      HStack {
        Text(verbatim: "−60 s")
        Spacer()
        Text(verbatim: stamp(cursor)).bold()
        Spacer()
        Text(verbatim: "0 s")
      }.monospacedDigit()
      HStack(spacing: 4) {
        VStack(spacing: 0) {
          ForEach(lanes, id: \.self) { lane in
            let title =
              lane == .network
              ? InspectorToolsL10n.string("Network")
              : InspectorDetailsL10n.string(lane.rawValue)
            Image(systemName: symbol(lane)).frame(width: 18, height: 20).help(title)
          }
          Image(systemName: "film").frame(height: 32)
        }.foregroundStyle(.secondary)
        GeometryReader { geometry in
          Canvas { context, size in
            func x(_ time: Double) -> CGFloat { size.width * (time - now + 60) / 60 }
            for (index, lane) in lanes.enumerated() {
              let y = CGFloat(index * 20)
              context.fill(
                Path(CGRect(x: 0, y: y, width: size.width, height: 19)),
                with: .color(.secondary.opacity(0.08)))
              for event in events where event.kind.lane == lane {
                let error = event.kind == .exception || event.kind == .networkError
                let rect = CGRect(
                  x: x(event.time) - 2, y: y + (error ? 2 : 5),
                  width: error ? 6 : 4, height: error ? 15 : 9)
                context.fill(
                  Path(roundedRect: rect, cornerRadius: 2), with: .color(color(event.kind)))
              }
            }
            var right = size.width
            for frame in frames.reversed() {
              let width = CGFloat(frame.image.width) * 30 / CGFloat(frame.image.height)
              let end = x(frame.time)
              if end <= right {
                context.draw(
                  Image(decorative: frame.image, scale: 1),
                  in: CGRect(x: end - width, y: 81, width: width, height: 30))
                right = end - width - 2
              }
            }
            let band = CGRect(
              x: x(range.lowerBound), y: 0,
              width: x(range.upperBound) - x(range.lowerBound), height: size.height)
            context.fill(Path(band), with: .color(.accentColor.opacity(0.18)))
            context.stroke(Path(band), with: .color(.accentColor), lineWidth: 1)
            context.fill(
              Path(CGRect(x: x(cursor) - 1, y: 0, width: 2, height: size.height)),
              with: .foreground)
          }
          .clipped().contentShape(Rectangle())
          .gesture(
            DragGesture(minimumDistance: 0).onChanged { value in
              model.seek(now - 60 + 60 * value.location.x / max(1, geometry.size.width))
            })
        }.frame(height: 112)
      }
    }
    .environment(\.layoutDirection, .leftToRight)
    .focusable()
    .onKeyPress(.leftArrow) {
      model.step(forward: false)
      return .handled
    }
    .onKeyPress(.rightArrow) {
      model.step(forward: true)
      return .handled
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(InspectorDetailsL10n.string("Event timeline"))
    .accessibilityValue(
      InspectorDetailsL10n.format(
        "Time %@, events: %@",
        arguments: [
          .string(InspectorDetailsL10n.ltr(stamp(cursor))), .string(String(count)),
        ])
    )
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: model.step(forward: true)
      case .decrement: model.step(forward: false)
      @unknown default: break
      }
    }
  }

  private func symbol(_ lane: EventScrubberModel.Lane) -> String {
    switch lane {
    case .interactions: "cursorarrow.click"
    case .network: "network"
    case .console: "terminal"
    case .rendering: "waveform.path.ecg"
    }
  }

  private nonisolated func color(_ kind: EventScrubberModel.Kind) -> Color {
    switch kind {
    case .exception, .networkError: .red
    case .longTask, .cls, .slowInteraction: .orange
    case .networkStart, .networkEnd: .blue
    case .console: .purple
    case .click, .keydown, .submit: .teal
    }
  }
}

extension EventScrubberModel.Kind {
  var title: String {
    switch self {
    case .click: "Click"
    case .keydown: "Key press"
    case .submit: "Form submission"
    case .networkStart: "Request started"
    case .networkEnd: "Request finished"
    case .networkError: "Request failed"
    case .console: "Console message"
    case .exception: "Error or exception"
    case .longTask: "Long task"
    case .cls: "Layout shift"
    case .slowInteraction: "Slow interaction"
    }
  }
}
