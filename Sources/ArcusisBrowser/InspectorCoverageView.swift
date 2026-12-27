// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorCoverageView: View {
  let model: InspectorCoverageModel
  let isPrivate: Bool

  var body: some View {
    InspectorSection(InspectorDetailsL10n.string("CSS and JavaScript coverage")) {
      VStack(alignment: .leading, spacing: 8) {
        Button {
          Task { await model.toggle() }
        } label: {
          if model.recording {
            Label(InspectorDetailsL10n.string("Stop and show coverage"), systemImage: "stop.circle")
          } else {
            Label(InspectorDetailsL10n.string("Start recording"), systemImage: "record.circle")
          }
        }.disabled(model.busy)
        if isPrivate { InspectorDetailsL10n.text("Private tabs record CSS only.") }
        if model.busy { ProgressView(InspectorDetailsL10n.string("Reading details…")) }
        if let failure = model.failure { Text(failure).foregroundStyle(.secondary) }
        if let rows = model.rows {
          if rows.isEmpty {
            InspectorDetailsL10n.text("No coverage data returned.")
          } else {
            InspectorDetailsL10n.text("Unused bytes").bold()
            if rows.contains(where: \.estimated) {
              InspectorDetailsL10n.text(
                "≈ Estimated from script offsets when source text is unavailable."
              )
              .foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
              VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                HStack {
                  ProgressView(value: Double(row.percent), total: 100)
                  Text(
                    verbatim:
                      "\(row.estimated ? "≈" : "")\(row.unused)/\(row.total) · \(row.percent)%"
                  )
                  .monospacedDigit()
                }
              }
              .environment(\.layoutDirection, .leftToRight)
              .accessibilityElement(children: .combine)
            }
          }
        }
      }.controlSize(.small).font(.system(size: 11))
    }
  }
}
