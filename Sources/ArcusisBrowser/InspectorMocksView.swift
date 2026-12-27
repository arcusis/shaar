// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorAPIView: View {
  @Bindable var model: InspectorStreamModel
  @State private var streams = false

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let origin = model.origin {
        Text(verbatim: origin).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
          .environment(\.layoutDirection, .leftToRight).textSelection(.enabled)
        Picker(InspectorL10n.string("API tools"), selection: $streams) {
          InspectorL10n.text("Mocks").tag(false)
          InspectorL10n.text("Streams").tag(true)
        }.pickerStyle(.segmented).labelsHidden()
        if streams {
          InspectorStreamView(model: model)
        } else {
          InspectorMocksView(model: model).id(origin)
        }
      } else {
        Text(InspectorToolsL10n.string("Page tools require an HTTP or HTTPS page."))
      }
    }.controlSize(.small).padding(12)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

struct InspectorMocksView: View {
  @Bindable var model: InspectorStreamModel
  @State private var draft: LocalhostMockRule?
  @State private var headers = ""

  init(model: InspectorStreamModel, editing rule: LocalhostMockRule? = nil) {
    self.model = model
    _draft = State(initialValue: rule)
    if let rule { _headers = State(initialValue: Self.headerText(rule)) }
  }

  private static func headerText(_ rule: LocalhostMockRule) -> String {
    let data = try? JSONEncoder().encode(rule.headers)
    return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Toggle(InspectorL10n.string("Bypass All"), isOn: $model.bypassAll).toggleStyle(.switch)
          Spacer()
          LabeledContent(InspectorL10n.string("Hits")) {
            Text(verbatim: String(model.hits)).monospacedDigit()
              .environment(\.layoutDirection, .leftToRight)
          }.fixedSize()
        }
        if model.storeFailed {
          InspectorL10n.text("Couldn’t read or save rules. Check the rule size and permissions.")
            .foregroundStyle(.red)
        }
        if model.mocksFailed {
          InspectorL10n.text("Couldn’t update mocks. Try toggling Bypass All.").foregroundStyle(
            .red)
        }
        Divider()
        if let draft = Binding($draft) {
          editor(draft)
        } else {
          Button(InspectorL10n.string("New rule"), systemImage: "plus") {
            if let origin = model.origin {
              edit(LocalhostMockRule(urlPattern: origin + "/*", originScope: origin))
            }
          }
          InspectorL10n.text("The first matching rule wins. Only this origin can use these rules.")
            .font(.caption).foregroundStyle(.secondary)
          ForEach(model.rules) { rule in
            HStack {
              Toggle(
                InspectorL10n.string("Enabled"),
                isOn: Binding(
                  get: { rule.enabled },
                  set: { value in
                    var next = rule
                    next.enabled = value
                    save(next)
                  }
                )
              ).labelsHidden().accessibilityLabel(
                InspectorL10n.string("Enabled") + " " + rule.urlPattern)
              Button {
                edit(rule)
              } label: {
                Text(verbatim: "\(rule.method.rawValue) \(rule.urlPattern) · \(rule.statusCode)")
                  .lineLimit(1).truncationMode(.middle).font(.caption.monospaced())
                  .environment(\.layoutDirection, .leftToRight)
              }.buttonStyle(.link).help(rule.urlPattern)
              Spacer()
              InspectorIconButton(InspectorL10n.string("Delete rule"), symbol: "trash") {
                model.save(model.rules.filter { $0.id != rule.id })
              }
            }
          }
        }
      }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
    }.scrollBounceBehavior(.basedOnSize)
  }

  private func edit(_ rule: LocalhostMockRule) {
    draft = rule
    headers = Self.headerText(rule)
  }

  private func save(_ rule: LocalhostMockRule) {
    var next = model.rules
    if let index = next.firstIndex(where: { $0.id == rule.id }) {
      next[index] = rule
    } else {
      next.insert(rule, at: 0)
    }
    if model.save(next) { draft = nil }
  }

  private func editor(_ rule: Binding<LocalhostMockRule>) -> some View {
    var candidate = rule.wrappedValue
    let fields = try? JSONDecoder().decode([String: String].self, from: Data(headers.utf8))
    candidate.headers = fields ?? [:]
    let validated = candidate
    return VStack(alignment: .leading, spacing: 10) {
      Menu(InspectorL10n.string("Fault presets")) {
        Button(InspectorL10n.string("500 Error")) {
          rule.statusCode.wrappedValue = 500
          rule.fault.wrappedValue = .none
        }
        Button(InspectorL10n.string("401 Unauthorized")) {
          rule.statusCode.wrappedValue = 401
          rule.fault.wrappedValue = .none
        }
        Button(InspectorL10n.string("+1500 ms latency")) {
          rule.latencyMs.wrappedValue = min(118500, rule.latencyMs.wrappedValue) + 1500
        }
        Button(InspectorL10n.string("Offline")) { rule.fault.wrappedValue = .networkError }
      }
      Picker(InspectorL10n.string("Match"), selection: rule.pattern) {
        InspectorL10n.text("Glob").tag(LocalhostMockRule.Pattern.glob)
        InspectorL10n.text("Regex").tag(LocalhostMockRule.Pattern.regex)
      }.pickerStyle(.segmented)
      TextField(InspectorL10n.string("URL pattern"), text: rule.urlPattern)
        .environment(\.layoutDirection, .leftToRight)
      Picker(InspectorL10n.string("Method"), selection: rule.method) {
        ForEach(LocalhostMockRule.Method.allCases, id: \.self) { method in
          Text(verbatim: method.rawValue).tag(method)
        }
      }
      Picker(InspectorL10n.string("Fault"), selection: rule.fault) {
        InspectorL10n.text("No fault").tag(LocalhostMockRule.Fault.none)
        InspectorL10n.text("Offline").tag(LocalhostMockRule.Fault.networkError)
        InspectorL10n.text("Timeout").tag(LocalhostMockRule.Fault.timeout)
        InspectorL10n.text("Truncated body").tag(LocalhostMockRule.Fault.truncatedBody)
      }
      number(InspectorL10n.string("Status code"), rule.statusCode)
      number(InspectorL10n.string("Latency (ms)"), rule.latencyMs)
      number(InspectorL10n.string("Jitter (ms)"), rule.jitterMs)
      jsonEditor(InspectorL10n.string("Headers (JSON)"), text: $headers, height: 48)
      jsonEditor(InspectorL10n.string("Response body (JSON)"), text: rule.bodyJSON, height: 100)
      if !validated.valid || fields == nil {
        InspectorL10n.text(
          "Check the pattern, status (200–599), delays (0–120000) and header strings."
        )
        .foregroundStyle(.secondary)
      }
      HStack {
        Button(InspectorL10n.string("Cancel")) { draft = nil }
        Spacer()
        Button(InspectorL10n.string("Save rule")) { save(validated) }
          .buttonStyle(.borderedProminent).disabled(!validated.valid || fields == nil)
      }
    }
  }

  private func number(_ label: String, _ value: Binding<Int>) -> some View {
    LabeledContent(label) {
      TextField(label, value: value, format: .number.grouping(.never))
        .labelsHidden().frame(width: 82).environment(\.layoutDirection, .leftToRight)
    }
  }

  private func jsonEditor(_ label: String, text: Binding<String>, height: CGFloat) -> some View {
    VStack(alignment: .leading) {
      Text(label).font(.caption)
      TextEditor(text: text).font(.caption.monospaced()).frame(height: height)
        .environment(\.layoutDirection, .leftToRight).accessibilityLabel(label)
        .border(.quaternary)
    }
  }
}
