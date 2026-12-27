// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct SSRHydrationDiffView: View {
  let model: SSRHydrationDiffModel
  let copy: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(InspectorDetailsL10n.string("Hydration mismatches"))
        .fontWeight(.semibold).accessibilityAddTraits(.isHeader)
      if !model.preDocument {
        Text(InspectorDetailsL10n.string("Reload to capture server HTML before hydration."))
          .foregroundStyle(.secondary)
      } else if model.signals.isEmpty {
        Text(InspectorDetailsL10n.string("No hydration warning detected."))
          .foregroundStyle(.secondary)
      }
      if !model.signals.isEmpty {
        Text(verbatim: InspectorDetailsL10n.ltr(model.summary)).font(
          .system(.caption, design: .monospaced))
        if !model.mismatches.isEmpty {
          Text(InspectorDetailsL10n.string("Possible differences since the initial render"))
            .foregroundStyle(.secondary)
        }
        ForEach(model.mismatches) { row in
          let diff = row.diff
          VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: InspectorDetailsL10n.ltr(row.id)).bold()
            line("Server HTML", diff.server, .red)
            line("Client HTML", diff.client, .green)
          }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        }
        Button {
          copy(model.prompt)
        } label: {
          Label(InspectorDetailsL10n.string("Copy Hydration Fix Prompt"), systemImage: "doc.on.doc")
        }
      }
    }
  }

  private func line(_ label: String, _ parts: [SSRHydrationDiffModel.Fragment], _ color: Color)
    -> some View
  {
    var value = AttributedString()
    for part in parts {
      var run = AttributedString(part.text)
      if part.changed {
        run.backgroundColor = color.opacity(0.24)
        run.underlineStyle = .single
      }
      value.append(run)
    }
    return VStack(alignment: .leading, spacing: 2) {
      Text(InspectorDetailsL10n.string(label)).foregroundStyle(.secondary)
      Text(parts.isEmpty ? AttributedString("∅") : value)
        .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.layoutDirection, .leftToRight)
    }.accessibilityElement(children: .combine)
  }
}
