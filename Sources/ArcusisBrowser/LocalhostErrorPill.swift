// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct LocalhostErrorPill: View {
  let state: LocalhostErrorPillState
  let reduceMotion: Bool
  var language: BrowserLanguage = .currentLaunchLanguage
  var inspector: () -> InspectorModel? = { nil }
  @State private var showing = false

  var body: some View {
    Group {
      if state.count > 0 {
        HStack(spacing: 4) {
          Button {
            showing.toggle()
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
          .popover(isPresented: $showing) {
            LocalhostIssuesView(state: state, inspector: inspector, showing: $showing)
              .shellLocalization()
          }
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
        .onDisappear { showing = false }
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: state.count > 0)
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
