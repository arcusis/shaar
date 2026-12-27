// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorEventListenersView: View {
  let inspector: InspectorModel
  let model: InspectorEventListenersModel
  var body: some View {
    InspectorSection(InspectorDetailsL10n.string("Event listeners")) {
      VStack(alignment: .leading, spacing: 6) {
        if inspector.selection?.locked == true {
          Button(InspectorDetailsL10n.string("Refresh listeners"), systemImage: "arrow.clockwise") {
            Task { await model.load() }
          }.disabled(model.busy)
          if model.busy {
            ProgressView(InspectorDetailsL10n.string("Reading details…"))
          } else if model.selectedID == inspector.selection?.id {
            if model.rows.isEmpty && model.failure == nil {
              InspectorDetailsL10n.text("No listeners on this element.")
            }
            if !inspector.isPrivate,
              model.rows.contains(where: {
                $0.url == nil && inspector.details.coverage.scriptURLs[$0.script] == nil
              })
            {
              InspectorDetailsL10n.text("Record coverage to match script IDs to source files.")
                .foregroundStyle(.secondary)
            }
            ForEach(model.rows) { listener in
              VStack(alignment: .leading, spacing: 3) {
                HStack {
                  Text(verbatim: listener.type).monospaced().environment(
                    \.layoutDirection, .leftToRight)
                  if listener.capture { InspectorDetailsL10n.text("Capture") }
                  if listener.passive { InspectorDetailsL10n.text("Passive") }
                  if listener.once { InspectorDetailsL10n.text("Once") }
                }
                let source = listener.source(inspector.details.coverage.scriptURLs)
                Button(source.label) {
                  if let local = source.local { model.open(local) }
                }
                .environment(\.layoutDirection, .leftToRight)
                .lineLimit(1).truncationMode(.middle).help(source.label)
                .disabled(source.local == nil)
                .accessibilityHint(InspectorDetailsL10n.text("Open in the selected editor"))
              }
            }
            if let failure = model.failure { Text(failure).foregroundStyle(.secondary) }
          }
        } else {
          InspectorDetailsL10n.text("Click an element to lock its details.")
        }
      }
      .font(.system(size: 11)).controlSize(.small)
      .task(id: inspector.selection?.locked == true ? inspector.selection?.id : nil) {
        await model.load()
      }
    }
  }
}
