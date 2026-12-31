// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorNetworkView: View {
  let model: InspectorPageToolsModel
  @State var selection: Int?
  @State private var filter = Filter.all
  @State private var query = ""

  enum Filter: String, CaseIterable {
    case all = "All"
    case api = "API"
    case errors = "Errors"
    case slow = "Slow"

    func matches(_ row: InspectorPageToolsModel.RequestRow, query: String) -> Bool {
      let included =
        switch self {
        case .all: true
        case .api: InspectorNetworkFormatter.isAPIRequest(row)
        case .errors: row.isError
        case .slow: InspectorNetworkFormatter.isSlow(row)
        }
      return included
        && (query.isEmpty || row.url.localizedCaseInsensitiveContains(query)
          || row.method.localizedCaseInsensitiveContains(query)
          || String(row.status).contains(query)
          || row.kind.localizedCaseInsensitiveContains(query))
    }
  }

  private var rows: [InspectorPageToolsModel.RequestRow] {
    model.requests.reversed().filter { filter.matches($0, query: query) }
  }

  var body: some View {
    VStack(spacing: 0) {
      InspectorLogFilter(selection: $filter, query: $query) {
        selection = nil
        model.clearRequests()
      }
      Divider()
      let visible = rows
      ScrollView {
        LazyVStack(spacing: 0) {
          Text(InspectorToolsL10n.plural("%d recent requests", count: visible.count))
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
          ForEach(visible) { row in
            Button {
              selection = selection == row.id ? nil : row.id
            } label: {
              NetworkSummary(row: row)
            }.buttonStyle(.plain)
              .background(selection == row.id ? Color.accentColor.opacity(0.12) : .clear)
              .accessibilityAddTraits(selection == row.id ? .isSelected : [])
              .contextMenu {
                Button(InspectorToolsL10n.string("Copy URL"), icon: .copyURL) {
                  model.inspector?.copy(row.url)
                }
              }
            if selection == row.id {
              NetworkDetails(model: model, row: row)
            }
            Divider()
          }
        }
      }
    }.onChange(of: model.inspector?.documentGeneration) { selection = nil }
  }
}

private struct NetworkSummary: View {
  let row: InspectorPageToolsModel.RequestRow

  var body: some View {
    VStack(spacing: 4) {
      HStack {
        Text(verbatim: row.method == "UNKNOWN" ? "—" : row.method).foregroundStyle(.secondary)
        let path = URL(string: row.url)?.path(percentEncoded: true) ?? row.url
        Text(verbatim: InspectorDetailsL10n.ltr(path.isEmpty ? "/" : path))
          .lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        Text(verbatim: row.status > 0 ? String(row.status) : row.isError ? "!" : "—")
          .fontWeight(.medium).padding(.horizontal, 6).padding(.vertical, 2)
          .foregroundStyle(row.isError ? Color.red : .primary)
          .background((row.isError ? Color.red : .secondary).opacity(0.12), in: Capsule())
      }
      HStack {
        Text(verbatim: InspectorDetailsL10n.ltr(row.kind)).lineLimit(1)
        Spacer()
        Text(verbatim: row.duration.map { String(format: "%.0f ms", $0) } ?? "—")
          .foregroundStyle(InspectorNetworkFormatter.isSlow(row) ? Color.orange : .secondary)
        Text(row.bytes.map(InspectorPageToolsView.bytes) ?? "—")
      }.foregroundStyle(.secondary)
    }.font(.system(.caption, design: .monospaced))
      .environment(\.layoutDirection, .leftToRight).padding(10).contentShape(Rectangle())
      .help(InspectorDetailsL10n.ltr(row.url))
  }
}

struct NetworkDetails: View {
  let model: InspectorPageToolsModel
  let row: InspectorPageToolsModel.RequestRow
  @State var showResponse = false
  @State private var replaying = false
  @State private var replayFailed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      code(row.url)
      if let error = row.error { code(error).foregroundStyle(.red) }
      actions
      Text(
        InspectorToolsL10n.string(
          "Copy and replay omit queries, request bodies and private headers.")
      )
      .foregroundStyle(.secondary)
      if replayFailed {
        Text(InspectorToolsL10n.string("Could not replay this request.")).foregroundStyle(.red)
      }
      Picker(InspectorToolsL10n.string("Details"), selection: $showResponse) {
        Text(InspectorToolsL10n.string("Headers")).tag(false)
        Text(InspectorToolsL10n.string("Response")).tag(true)
      }.labelsHidden().pickerStyle(.segmented)
      if showResponse {
        NetworkResponse(model: model, row: row)
      } else {
        headers(InspectorToolsL10n.string("Request headers"), row.headers)
        headers(InspectorToolsL10n.string("Response headers"), row.responseHeaders)
      }
    }.font(.caption).controlSize(.small).padding(10)
  }

  private var actions: some View {
    HStack(spacing: 5) {
      Button(InspectorToolsL10n.string("Copy cURL")) {
        model.inspector?.copy(InspectorNetworkFormatter.curl(row))
      }
      Button(InspectorToolsL10n.string("Copy fetch")) {
        model.inspector?.copy(InspectorNetworkFormatter.fetch(row))
      }
      Button(InspectorToolsL10n.string("Replay")) {
        replaying = true
        replayFailed = false
        Task {
          defer { replaying = false }
          do { try await model.replay(row) } catch { replayFailed = true }
        }
      }.disabled(
        replaying
          || !InspectorNetworkFormatter.canReplay(row, origin: model.inspector?.target.origin))
    }.disabled(row.method == "UNKNOWN")
  }

  private func headers(_ title: String, _ values: [[String: String]]) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).fontWeight(.semibold)
      if values.isEmpty {
        Text(InspectorToolsL10n.string("Unavailable")).foregroundStyle(.secondary)
      } else {
        ForEach(Array(values.enumerated()), id: \.offset) { _, header in
          code((header["name"] ?? "") + ": " + (header["value"] ?? ""))
        }
      }
    }
  }

  private func code(_ value: String) -> some View {
    Text(verbatim: InspectorDetailsL10n.ltr(value)).font(.system(.caption, design: .monospaced))
      .textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
  }
}

private struct NetworkResponse: View {
  let model: InspectorPageToolsModel
  let row: InspectorPageToolsModel.RequestRow
  @State private var text: String?
  @State private var unavailable = false

  var body: some View {
    Group {
      if let text {
        ScrollView([.horizontal, .vertical]) {
          Text(verbatim: InspectorDetailsL10n.ltr(text))
            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        }.environment(\.layoutDirection, .leftToRight).frame(height: 190)
      } else if unavailable {
        Text(
          InspectorToolsL10n.string("Response unavailable. Only text up to 1 MiB can be displayed.")
        )
        .foregroundStyle(.secondary)
      } else {
        ProgressView().controlSize(.small)
      }
    }.task(id: row.duration) {
      do {
        let body = try await model.responseBody(for: row)
        let result = await Task.detached { InspectorNetworkFormatter.prettyJSON(body) }.value
        try Task.checkCancellation()
        text = result
      } catch {
        if !Task.isCancelled { unavailable = true }
      }
    }
  }
}
