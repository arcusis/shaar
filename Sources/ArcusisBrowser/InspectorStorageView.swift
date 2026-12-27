// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

struct InspectorStorageView: View {
  static func backendFailureMessage(
    for error: Error, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    InspectorToolsL10n.backendError(error.localizedDescription, language: language)
  }

  static func entryAccessibilityTraits(isSelected: Bool) -> AccessibilityTraits {
    isSelected ? .isSelected : []
  }

  @Bindable var model: InspectorPageToolsModel
  // The diagnostics poller only knows local, session and cookies.
  @State private var cockpitArea: String?
  @State private var selected: String?
  @State private var key = ""
  @State private var value = ""
  @State private var cookie: InspectorPageToolsModel.Cookie?
  @State private var editing = false
  @State private var reading = false
  @State private var error: String?
  @State private var document = -1

  var body: some View {
    VStack(spacing: 0) {
      ViewThatFits(in: .horizontal) {
        picker.pickerStyle(.segmented).fixedSize().controlSize(.small)
        picker.pickerStyle(.segmented).fixedSize().controlSize(.mini)
        picker.pickerStyle(.menu).controlSize(.small)
      }.labelsHidden().padding(10)
      if let cockpitArea {
        InspectorStorageCockpitView(
          tools: model, page: cockpitArea == "indexedDB" ? .databases : .services
        )
        .id(
          "\(cockpitArea)-\(model.developer.documentGeneration)-\(model.inspector?.documentGeneration ?? -1)"
        )
      } else {
        editor
      }
    }
    .onChange(of: model.developer.documentGeneration) { _, _ in
      reset()
      if cockpitArea == nil { refresh() }
    }
  }

  private var picker: some View {
    Picker(
      InspectorToolsL10n.string("Storage area"),
      selection: Binding(
        get: { cockpitArea ?? model.storageArea },
        set: { area in
          reset()
          if area == "indexedDB" || area == "services" {
            cockpitArea = area
          } else {
            cockpitArea = nil
            model.storageArea = area
            refresh()
          }
        })
    ) {
      Text(InspectorToolsL10n.string("Local")).tag("local")
      Text(InspectorToolsL10n.string("Session")).tag("session")
      Text(InspectorToolsL10n.string("Cookies")).tag("cookies")
      Text(InspectorToolsL10n.string("IndexedDB")).tag("indexedDB")
      Text(InspectorToolsL10n.string("Cache & SW")).tag("services")
    }
  }

  private var editor: some View {
    VStack(spacing: 0) {
      HStack {
        Text(
          model.storageArea == "cookies"
            ? InspectorToolsL10n.plural(
              "%d cookies for this URL", count: model.cookies.count)
            : InspectorToolsL10n.plural(
              "%d keys · current origin", count: model.storage.count)
        )
        .font(.system(size: 11)).foregroundStyle(.secondary)
        Spacer()
        InspectorIconButton(InspectorToolsL10n.string("Refresh storage"), symbol: "arrow.clockwise")
        { refresh() }
        InspectorIconButton(InspectorToolsL10n.string("Add entry"), symbol: "plus") {
          reset()
          document = model.inspector?.documentGeneration ?? -1
          editing = true
        }
      }.padding(.horizontal, 12).padding(.bottom, 10)
      Divider()
      ScrollView {
        LazyVStack(spacing: 0) {
          if model.storageArea == "cookies" {
            ForEach(model.cookies) { cookie in
              entry(
                cookie.name, preview: cookie.value,
                detail: cookie.domain + cookie.path
                  + (cookie.raw["httpOnly"] as? Bool == true ? " · HttpOnly" : ""), id: cookie.id
              ) {
                reset()
                document = model.inspector?.documentGeneration ?? -1
                self.cookie = cookie
                selected = cookie.id
                key = cookie.name
                value = cookie.value
                editing = true
              }
            }
          } else {
            ForEach(model.storage) { row in
              entry(
                row.key, preview: row.preview,
                detail: InspectorToolsL10n.plural(
                  "%d characters", count: row.length),
                id: row.id
              ) {
                select(row)
              }
            }
          }
          if model.storageLimited {
            Text(
              model.storageArea == "cookies"
                ? InspectorToolsL10n.string("Showing up to 200 cookies.")
                : InspectorToolsL10n.string("Showing up to 200 keys; oversized keys omitted.")
            ).font(.system(size: 11))
              .foregroundStyle(.secondary).padding(12)
          }
        }
      }.frame(maxHeight: editing ? 200 : .infinity)
      if editing {
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 9) {
            Text(InspectorToolsL10n.string(selected == nil ? "New entry" : "Edit value")).font(
              .system(size: 11, weight: .semibold))
            TextField(InspectorToolsL10n.string("Key"), text: $key).environment(
              \.layoutDirection, .leftToRight
            ).textFieldStyle(.roundedBorder)
              .disabled(selected != nil)
              .accessibilityLabel(InspectorToolsL10n.string("Key"))
            TextEditor(text: $value).environment(\.layoutDirection, .leftToRight).font(
              .system(size: 11, design: .monospaced)
            )
            .frame(height: 120).border(.secondary.opacity(0.2))
            .accessibilityLabel(InspectorToolsL10n.string("Value"))
            if let cookie {
              Text(
                cookie.editable
                  ? InspectorToolsL10n.string(
                    "Domain, path, expiry, partition and security flags are preserved.")
                  : InspectorToolsL10n.string("Opaque partition cookie · read only")
              )
              .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            HStack {
              if selected != nil {
                Button(InspectorToolsL10n.string("Delete"), role: .destructive) {
                  save(deleting: true)
                }.disabled(
                  reading || cookie?.editable == false)
              }
              Spacer()
              Button(InspectorToolsL10n.string("Cancel"), role: .cancel, action: reset)
                .keyboardShortcut(.cancelAction)
              Button(InspectorToolsL10n.string("Save")) { save(deleting: false) }.disabled(
                reading || cookie?.editable == false
                  || (model.storageArea == "cookies" && key.isEmpty))
            }.controlSize(.small).font(.system(size: 11))
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(.secondary) }
          }.padding(12)
        }.frame(maxHeight: 340).layoutPriority(1)
      }
    }
  }

  private func entry(
    _ key: String, preview: String, detail: String, id: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 5) {
        Text(key).font(.system(size: 11, weight: .medium, design: .monospaced)).lineLimit(1)
          .truncationMode(.middle)
        Text(preview).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
          .lineLimit(2)
        Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
          .truncationMode(.middle)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(selected == id ? Color.accentColor.opacity(0.08) : .clear)
        .contentShape(Rectangle()).overlay(alignment: .bottom) { Divider() }
    }.buttonStyle(.plain)
      .environment(\.layoutDirection, .leftToRight)
      .accessibilityAddTraits(Self.entryAccessibilityTraits(isSelected: selected == id))
  }

  private func select(_ row: InspectorPageToolsModel.StorageRow) {
    reset()
    document = model.inspector?.documentGeneration ?? -1
    selected = row.id
    key = row.key
    reading = true
    editing = true
    let generation = document
    let area = model.storageArea
    Task {
      do {
        let full = try await model.storageValue(key: row.key)
        guard generation == document, area == model.storageArea, selected == row.id else { return }
        value = full
      } catch { self.error = Self.backendFailureMessage(for: error) }
      if generation == document, area == model.storageArea, selected == row.id { reading = false }
    }
  }

  private func refresh() {
    Task {
      do { try await model.loadStorage() } catch {
        self.error = Self.backendFailureMessage(for: error)
      }
    }
  }

  private func save(deleting: Bool) {
    guard document == model.inspector?.documentGeneration else {
      reset()
      return
    }
    reading = true
    let generation = document
    Task {
      if model.storageArea == "cookies" {
        if deleting, let cookie {
          await model.deleteCookie(cookie)
        } else {
          await model.writeCookie(cookie, name: key, value: value)
        }
      } else {
        await model.writeStorage(key: key, value: deleting ? nil : value)
      }
      guard generation == document else { return }
      reading = false
      if let failure = model.failure { error = failure } else { reset() }
    }
  }

  private func reset() {
    selected = nil
    cookie = nil
    key = ""
    value = ""
    error = nil
    editing = false
    reading = false
    document = -1
  }
}

struct InspectorStorageCockpitView: View {
  @State private var model: InspectorStorageCockpitModel

  init(tools: InspectorPageToolsModel, page: InspectorStorageCockpitModel.Page) {
    _model = State(initialValue: InspectorStorageCockpitModel(tools: tools, page: page))
  }

  var body: some View {
    InspectorStorageContent(model: model)
      .task { await model.load(model.page) }
  }
}

struct InspectorStorageContent: View {
  let model: InspectorStorageCockpitModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        if let parent = model.page.parent {
          InspectorIconButton(InspectorToolsL10n.string("Back"), symbol: "chevron.backward") {
            Task { await model.load(parent) }
          }
        }
        StorageLiteral(value: model.origin ?? InspectorToolsL10n.string("Unavailable"))
          .lineLimit(1).truncationMode(.middle)
        Spacer()
        if model.busy {
          ProgressView().controlSize(.small)
            .accessibilityLabel(InspectorToolsL10n.string("Reading page…"))
        }
        InspectorIconButton(InspectorToolsL10n.string("Refresh storage"), symbol: "arrow.clockwise")
        {
          Task { await model.load(model.page) }
        }
      }.disabled(model.pending != nil)
      Divider()
      if let message = model.message {
        Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if let action = model.pending {
        confirmation(action)
      }
      ScrollView {
        if let snapshot = model.snapshot {
          switch model.page {
          case .databases, .stores, .records:
            InspectorIndexedDBView(model: model, snapshot: snapshot)
          case .services, .entries:
            InspectorServiceWorkerView(model: model, snapshot: snapshot)
          }
        }
      }.disabled(model.pending != nil)
      if let snapshot = model.snapshot, model.pending == nil {
        if snapshot.more || model.page.request.offset > 0 {
          HStack {
            pageButton(forward: false)
            Spacer()
            let offset = model.page.request.offset
            if !snapshot.rows.isEmpty {
              StorageLiteral(value: "\(offset + 1)–\(offset + snapshot.rows.count)")
            }
            Spacer()
            pageButton(forward: true).disabled(!snapshot.more)
          }
        }
        Divider()
        Button(InspectorStorageCockpitModel.Action.clearOrigin.title, role: .destructive) {
          model.request(.clearOrigin)
        }.frame(maxWidth: .infinity)
      }
    }.disabled(model.busy).font(.system(size: 11)).controlSize(.small)
      .padding(.horizontal, 12).padding(.bottom, 10)
  }

  private func pageButton(forward: Bool) -> some View {
    let next = model.page.shifted(forward: forward)
    return Button(InspectorToolsL10n.string(forward ? "Next" : "Previous")) {
      if let next { Task { await model.load(next) } }
    }.disabled(next == nil)
  }

  private func confirmation(_ action: InspectorStorageCockpitModel.Action) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(action.title).bold().accessibilityAddTraits(.isHeader)
      if action == .clearOrigin {
        Text(
          InspectorToolsL10n.string(
            "Clear local and session storage, delete IndexedDB databases and caches, and unregister service workers? Cookies will be kept."
          )
        ).fixedSize(horizontal: false, vertical: true)
      } else {
        if let name = model.page.request.name { StorageLiteral(value: name).lineLimit(2) }
        if let store = model.page.request.store { StorageLiteral(value: store).lineLimit(2) }
        if case .deleteEntry(let url) = action { StorageLiteral(value: url).lineLimit(3) }
      }
      HStack {
        Button(InspectorToolsL10n.string("Cancel"), role: .cancel) { model.cancel() }
          .keyboardShortcut(.cancelAction)
        Spacer()
        Button(action.title, role: .destructive) { Task { await model.confirm() } }
      }
      Divider()
    }
  }
}

struct StorageLiteral: View {
  let value: String

  var body: some View {
    Text(verbatim: value.isEmpty ? "\"\"" : value)
      .font(.system(size: 11, design: .monospaced))
      .frame(maxWidth: .infinity, alignment: .leading)
      .environment(\.layoutDirection, .leftToRight)
  }
}
