// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorStreamView: View {
  @Bindable var model: InspectorStreamModel
  @State private var selectedID: Int?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Toggle(InspectorL10n.string("Record streams"), isOn: $model.recording).toggleStyle(.switch)
        Spacer()
        Button(InspectorL10n.string("Clear frames")) { model.clear() }
          .disabled(model.streams.isEmpty)
      }
      if model.streamsFailed {
        InspectorL10n.text("Couldn’t update capture. Try toggling recording.").foregroundStyle(.red)
      }
      if let stream = model.streams.first(where: { $0.id == selectedID }) ?? model.streams.last {
        Picker(
          InspectorL10n.string("Stream"),
          selection: Binding(
            get: { stream.id }, set: { selectedID = $0 }
          )
        ) {
          ForEach(model.streams) { item in
            Text(verbatim: "#\(item.id) \(item.kind) \(item.url)").tag(item.id)
          }
        }.labelsHidden().environment(\.layoutDirection, .leftToRight).lineLimit(1)
        metrics(stream.parser)
        InspectorL10n.text("Text preview").font(.headline).accessibilityAddTraits(.isHeader)
        ScrollView {
          Text(verbatim: stream.parser.preview).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 160)
        if stream.parser.previewTruncated {
          InspectorL10n.text("Preview truncated").font(.caption)
        }
        Divider()
        InspectorL10n.text("Raw frames").font(.headline).accessibilityAddTraits(.isHeader)
        ScrollView {
          LazyVStack(alignment: .leading) {
            ForEach(stream.frames.reversed()) { frame in
              Text(verbatim: (frame.sent ? "↑ " : "↓ ") + String(format: "%.1f ms", frame.ms))
                .foregroundStyle(.secondary)
              Text(verbatim: frame.raw).textSelection(.enabled)
              Divider()
            }
          }.font(.caption.monospaced()).environment(\.layoutDirection, .leftToRight)
        }.id(stream.id)
      } else {
        InspectorL10n.text(
          "Record before starting a request. The last 500 frames or 2 MiB per stream stay in memory."
        )
        .foregroundStyle(.secondary)
      }
    }
  }

  private func metrics(_ parser: AITokenStreamParser) -> some View {
    VStack(spacing: 4) {
      if let provider = parser.provider { Text(verbatim: provider.rawValue).bold() }
      metric(
        InspectorL10n.string("Time to first token"),
        parser.ttftMs.map { String(format: "%.1f ms", $0) })
      metric(InspectorL10n.string("Elapsed"), String(format: "%.1f ms", parser.elapsedMs))
      metric(InspectorL10n.string("Chunks"), String(parser.chunkCount))
      metric(
        InspectorL10n.string("Tokens per second"),
        parser.tokensPerSecond.map {
          (parser.outputTokens == nil ? "≈ " : "") + String(format: "%.1f", $0)
        })
      if parser.outputTokens == nil {
        InspectorL10n.text("Estimated using one token per text chunk until usage arrives.")
          .foregroundStyle(.secondary)
      }
    }.font(.caption)
  }

  private func metric(_ label: String, _ value: String?) -> some View {
    LabeledContent(label) {
      Text(verbatim: value ?? "—").monospacedDigit().environment(\.layoutDirection, .leftToRight)
    }
  }
}
