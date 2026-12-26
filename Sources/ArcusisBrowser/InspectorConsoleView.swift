// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorConsoleView: View {
  let model: InspectorPageToolsModel
  private enum Filter: String, CaseIterable {
    case all = "All"
    case errors = "Errors"
    case warnings = "Warnings"
  }
  @State private var filter = Filter.all
  @State private var query = ""

  private var rows: [InspectorPageToolsModel.ConsoleRow] {
    model.console.reversed().filter { row in
      (filter == .all || (filter == .errors ? row.isError : row.isWarning))
        && (query.isEmpty || row.message.localizedCaseInsensitiveContains(query)
          || row.stack.contains {
            $0.source.localizedCaseInsensitiveContains(query)
              || $0.function.localizedCaseInsensitiveContains(query)
          })
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      InspectorLogFilter(selection: $filter, query: $query, clear: model.clearConsole)
      Divider()
      let visible = rows
      ScrollView {
        LazyVStack(spacing: 0) {
          HStack {
            Text(InspectorToolsL10n.plural("%d recent messages", count: visible.count))
            Spacer()
            Button(InspectorToolsL10n.string("Copy")) {
              model.inspector?.copy(
                visible.reversed().map { "[\($0.level)] \($0.message)" }
                  .joined(separator: "\n"))
            }.controlSize(.small)
          }.font(.caption).padding(10)
          ForEach(visible) { row in
            ConsoleMessage(row: row, inspector: model.inspector)
            Divider()
          }
        }
      }
      Divider()
      ConsolePrompt(model: model).id(model.inspector?.documentGeneration)
    }
  }
}

struct InspectorLogFilter<Filter: CaseIterable & Hashable & RawRepresentable>: View
where Filter.RawValue == String {
  @Binding var selection: Filter
  @Binding var query: String
  let clear: () -> Void

  var body: some View {
    VStack(spacing: 6) {
      Picker(InspectorToolsL10n.string("Filter"), selection: $selection) {
        ForEach(Array(Filter.allCases), id: \.self) { item in
          Text(InspectorToolsL10n.string(item.rawValue)).tag(item)
        }
      }.pickerStyle(.segmented).labelsHidden()
      HStack {
        TextField(InspectorToolsL10n.string("Search"), text: $query)
        Button(InspectorToolsL10n.string("Clear"), action: clear)
      }
    }.controlSize(.small).padding(10)
  }
}

private struct ConsoleMessage: View {
  let row: InspectorPageToolsModel.ConsoleRow
  let inspector: InspectorModel?
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        if !row.stack.isEmpty {
          Button {
            expanded.toggle()
          } label: {
            Image(systemName: expanded ? "chevron.down" : InspectorL10n.forwardChevron())
              .frame(width: 20, height: 20).contentShape(Rectangle())
          }.buttonStyle(.plain)
            .accessibilityLabel(InspectorToolsL10n.string(expanded ? "Hide stack" : "Show stack"))
        }
        Text(verbatim: row.level.uppercased()).fontWeight(.semibold)
          .foregroundStyle(row.isError ? Color.red : row.isWarning ? .orange : .primary)
        if row.occurrences > 1 {
          Text(InspectorToolsL10n.plural("%d occurrences", count: row.occurrences))
        }
        Spacer()
        Text(Date(timeIntervalSince1970: row.time / 1000), style: .time).foregroundStyle(.secondary)
      }.font(.caption)
      Text(verbatim: InspectorDetailsL10n.ltr(row.message)).textSelection(.enabled)
        .environment(\.layoutDirection, .leftToRight)
      if expanded {
        ForEach(Array(row.stack.enumerated()), id: \.offset) { _, frame in
          HStack {
            Text(verbatim: InspectorDetailsL10n.ltr(frame.function)).lineLimit(1)
            InspectorSourceChip(source: frame.source, inspector: { inspector })
          }
        }
      }
    }.font(.system(.caption, design: .monospaced)).padding(10)
  }
}

struct InspectorSourceChip: View {
  let source: String
  let inspector: () -> InspectorModel?
  @State private var failed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let location = InspectorSourceLocation.stackLocation(source) {
        let name = (location.path as NSString).lastPathComponent
        Button {
          failed = inspector()?.sourceActions.openStackSource(source) != true
        } label: {
          Text(verbatim: InspectorDetailsL10n.ltr(name + (location.line.map { ":\($0)" } ?? "")))
            .lineLimit(1).truncationMode(.middle)
        }
        .controlSize(.small).help(InspectorDetailsL10n.ltr(source))
        if failed {
          Text(InspectorToolsL10n.string("Could not open this source in a confirmed project."))
            .foregroundStyle(.secondary)
        }
      } else {
        Text(verbatim: InspectorDetailsL10n.ltr(source)).lineLimit(2).textSelection(.enabled)
      }
    }.font(.system(.caption, design: .monospaced)).environment(\.layoutDirection, .leftToRight)
  }
}

private struct ConsolePrompt: View {
  let model: InspectorPageToolsModel
  @State private var input = ""
  @State private var history: [String] = []
  @State private var cursor = 0
  @State private var draft = ""

  var body: some View {
    HStack {
      Image(systemName: "terminal").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField(InspectorToolsL10n.string("Run JavaScript"), text: $input)
        .textFieldStyle(.plain).font(.system(.body, design: .monospaced))
        .onSubmit(run)
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
          guard key.modifiers.intersection([.shift, .command, .control, .option]).isEmpty,
            !history.isEmpty
          else { return .ignored }
          if cursor == history.count { draft = input }
          cursor = min(history.count, max(0, cursor + (key.key == .upArrow ? -1 : 1)))
          input = cursor == history.count ? draft : history[cursor]
          return .handled
        }
    }.environment(\.layoutDirection, .leftToRight).padding(10)
  }

  private func run() {
    let expression = input
    guard !expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    input = ""
    if history.last != expression { history.append(expression) }
    if history.count > 50 { history.removeFirst() }
    cursor = history.count
    draft = ""
    Task { await model.evaluateConsole(expression) }
  }
}
