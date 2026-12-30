// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct LocalhostStudioPopover: View {
  let engine: BrowserEngine
  let store: BrowserStore
  let model: DeveloperPageModel
  let target: SiteControlTarget
  let servers: [LocalhostServer]
  let reportSiteActionFailure: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var confirmClear = false
  @State private var busy = false
  @State private var failure: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      pageActions
      if !servers.isEmpty {
        Menu {
          ForEach(servers, id: \.port) { server in
            Button {
              guard engine.siteControlTarget == target else { return }
              if engine.navigateCurrentPage(to: server.url) {
                dismiss()
              } else {
                failure = ShellL10n.string("Could not complete the site action. Try again.")
              }
            } label: {
              Text(verbatim: InspectorDetailsL10n.ltr(server.url.absoluteString))
            }
          }
        } label: {
          Label(BrowserLocalization.string("Local Servers"), systemImage: "server.rack")
        }
      }
      Divider()
      simulations
      if let scope = LocalhostPersonaStore.Scope(target: target, isPrivate: store.isPrivate) {
        Divider()
        PersonaControls(scope: scope, model: model, busy: $busy, failure: $failure)
      }
      if let group = store.preferences.environmentGroup(for: target)
        ?? LocalhostEnvironmentGroup(localURL: target.url)
      {
        Divider()
        EnvironmentControls(
          group: group, engine: engine, store: store, target: target, failure: $failure)
      }
      if let message = failure ?? model.failure {
        Text(message).font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .disabled(busy || engine.siteControlTarget != target || model.target != target)
    .controlSize(.small)
    .buttonStyle(.bordered)
    .padding(14)
    .frame(width: 320)
    .confirmationDialog(
      ShellL10n.string("Clear site data for this page?"), isPresented: $confirmClear
    ) {
      Button(ShellL10n.string("Clear Site Data"), role: .destructive) {
        run { try await engine.perform(.clearSiteData, for: target) }
      }
      Button(ShellL10n.string("Cancel"), role: .cancel) {}
    }
  }

  @ViewBuilder private var pageActions: some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text(InspectorToolsL10n.string("Localhost Studio")).font(.headline)
        Text(verbatim: target.host).font(.callout).monospacedDigit().foregroundStyle(.secondary)
          .lineLimit(1).truncationMode(.middle).environment(\.layoutDirection, .leftToRight)
      }
      Spacer()
      if busy || model.applying { ProgressView().controlSize(.mini) }
      Menu {
        Button(ShellL10n.string("Copy URL"), icon: .copyURL) {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(target.url.absoluteString, forType: .string)
        }
        Button(ShellL10n.string("Clear Site Data"), icon: .delete, role: .destructive) {
          confirmClear = true
        }
      } label: {
        Label(ShellL10n.string("Development page actions"), systemImage: "ellipsis.circle")
      }.menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize()
    }
    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
      GridRow {
        action(ShellL10n.string("Hard Reload"), "arrow.clockwise") {
          run { try await engine.perform(.hardReload, for: target) }
        }
        action(InspectorToolsL10n.string("Nuke SW & Cache"), "trash") {
          run { try await model.nukeServiceWorkerAndHardReload() }
        }
        .help(
          InspectorToolsL10n.string(
            "Remove service workers and cached resources, then hard reload."))
      }
      GridRow {
        action(InspectorToolsL10n.string("Inspector"), "scope") {
          dismiss()
          engine.toggleInspector(for: target)
        }
        action(InspectorToolsL10n.string("Stock F12"), "wrench.and.screwdriver") {
          dismiss()
          engine.togglePublicDeveloperTools()
        }
      }
    }
  }

  private func action(_ title: String, _ icon: String, perform: @escaping () -> Void) -> some View {
    Button(action: perform) {
      Label(title, systemImage: icon).frame(maxWidth: .infinity, minHeight: 19)
    }
  }

  private func run(_ operation: @escaping @MainActor () async throws -> Void) {
    busy = true
    failure = nil
    Task {
      defer { busy = false }
      do {
        try await operation()
        dismiss()
      } catch {
        dismiss()
        reportSiteActionFailure()
      }
    }
  }

  @ViewBuilder private var simulations: some View {
    HStack {
      Text(InspectorToolsL10n.string("Emulation")).font(.headline)
      Spacer()
      Button(InspectorToolsL10n.string("Reset all")) {
        model.set(DeveloperSimulation())
      }.disabled(!model.hasActiveSimulation)
    }
    Picker(InspectorToolsL10n.string("Viewport"), selection: binding(\.device)) {
      Text(InspectorToolsL10n.string("Desktop")).tag(DeveloperSimulation.Device.desktop)
      Text(InspectorToolsL10n.string("Phone")).tag(DeveloperSimulation.Device.phone)
      Text(InspectorToolsL10n.string("Tablet")).tag(DeveloperSimulation.Device.tablet)
    }.pickerStyle(.segmented)
    Picker(InspectorToolsL10n.string("Appearance"), selection: binding(\.colorScheme)) {
      ForEach(DeveloperSimulation.ColorScheme.allCases, id: \.self) { Text($0.title).tag($0) }
    }.pickerStyle(.segmented)
    HStack {
      Picker(InspectorToolsL10n.string("Network"), selection: binding(\.network)) {
        ForEach(DeveloperSimulation.Network.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      Toggle(InspectorToolsL10n.string("Disable cache"), isOn: binding(\.disableCache))
    }
  }

  private func binding<T>(_ path: WritableKeyPath<DeveloperSimulation, T>) -> Binding<T> {
    Binding(
      get: { model.simulation[keyPath: path] },
      set: { value in
        var next = model.simulation
        next[keyPath: path] = value
        model.set(next)
      })
  }
}

private struct PersonaControls: View {
  let scope: LocalhostPersonaStore.Scope
  let model: DeveloperPageModel
  @Binding var busy: Bool
  @Binding var failure: String?
  @State private var personas: [LocalhostPersonaStore.Persona] = []
  @State private var name = ""
  @State private var naming = false
  @State private var deleting: LocalhostPersonaStore.Persona?
  private let store = LocalhostPersonaStore.shared

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text(InspectorToolsL10n.string("Auth & Storage")).font(.headline)
        Spacer()
        if !naming {
          Button(InspectorToolsL10n.string("Save current state")) { naming = true }
        }
      }
      ScrollView(.horizontal) {
        HStack {
          Button(InspectorToolsL10n.string("Logged Out")) {
            run { try await scope.restore(.init(), on: model) }
          }
          ForEach(personas) { persona in
            HStack(spacing: 2) {
              Button(persona.name) {
                run {
                  let snapshot = try await store.snapshot(persona, in: scope)
                  try await scope.restore(snapshot, on: model)
                }
              }
              Button {
                deleting = persona
              } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
              }.buttonStyle(.plain)
                .accessibilityLabel(
                  InspectorToolsL10n.format("Delete %@", arguments: [.string(persona.name)]))
            }
          }
        }.padding(.vertical, 2)
      }
      .fixedSize(horizontal: false, vertical: true)
      if naming {
        HStack {
          TextField(InspectorToolsL10n.string("Persona name"), text: $name)
          Button(ShellL10n.string("Cancel")) { naming = false }
          Button(InspectorToolsL10n.string("Save")) {
            run {
              let snapshot = try await scope.capture(from: model)
              _ = try await store.save(snapshot, named: name, in: scope)
              name = ""
              naming = false
            }
          }
          .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        Text(
          InspectorToolsL10n.string(
            "Cookies and web storage are saved on this Mac without encryption.")
        )
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
    .task { await refresh() }
    .confirmationDialog(
      InspectorToolsL10n.string("Delete saved persona?"),
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
      presenting: deleting
    ) { persona in
      Button(InspectorToolsL10n.string("Delete"), role: .destructive) {
        run { try await store.delete(persona, in: scope) }
      }
      Button(ShellL10n.string("Cancel"), role: .cancel) {}
    }
  }

  private func refresh() async {
    do {
      personas = try await store.personas(in: scope)
    } catch {
      failure = InspectorToolsL10n.string("Could not load saved personas.")
    }
  }

  private func run(_ operation: @escaping @MainActor () async throws -> Void) {
    busy = true
    failure = nil
    Task {
      defer { busy = false }
      do {
        try await operation()
        await refresh()
      } catch {
        failure = InspectorToolsL10n.string(
          "Could not complete the persona action. Check the page and try again.")
      }
    }
  }
}

private struct EnvironmentControls: View {
  typealias Destination = LocalhostEnvironmentGroup.Label
  let group: LocalhostEnvironmentGroup
  let engine: BrowserEngine
  let store: BrowserStore
  let target: SiteControlTarget
  @Binding var failure: String?
  @Environment(\.dismiss) private var dismiss
  @State private var editing: Destination?
  @State private var address = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text(InspectorToolsL10n.string("Environment")).font(.headline)
        Spacer()
        Menu(InspectorToolsL10n.string("Edit origins")) {
          ForEach(Destination.allCases.dropFirst(), id: \.self) { item in
            Button(item.title) { edit(item) }
          }
        }.fixedSize()
      }
      HStack(spacing: 4) {
        ForEach(Destination.allCases, id: \.self) { item in
          let selected = group[item] == target.origin
          Button(item.title) {
            if let origin = group[item] { navigate(origin) } else { edit(item) }
          }
          .tint(selected ? Color.accentColor : nil)
          .accessibilityAddTraits(selected ? .isSelected : [])
          .accessibilityValue(
            group[item].map(InspectorDetailsL10n.ltr) ?? InspectorToolsL10n.string("Set origin")
          )
          .help(
            group[item].map(InspectorDetailsL10n.ltr) ?? InspectorToolsL10n.string("Set origin"))
        }
      }
      if let editing {
        TextField(editing.title, text: $address, prompt: Text(verbatim: "https://…"))
          .environment(\.layoutDirection, .leftToRight).monospacedDigit()
        HStack {
          Text(editing.title).font(.callout)
          Spacer()
          Button(ShellL10n.string("Cancel")) { self.editing = nil }
          Button(InspectorToolsL10n.string("Save")) { save(editing) }
        }
      } else {
        Text(InspectorToolsL10n.string("Option-click to open in Split View."))
          .font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private func edit(_ item: Destination) {
    editing = item
    address = group[item] ?? ""
    failure = nil
  }

  private func save(_ item: Destination) {
    var next = group
    guard next.set(address, for: item),
      store.preferences.saveEnvironmentGroup(next, for: target.profileID)
    else {
      failure =
        store.preferences.storageNotice
        ?? InspectorToolsL10n.string("Enter a unique HTTP or HTTPS origin without a path.")
      return
    }
    failure = nil
    editing = nil
  }

  private func navigate(_ origin: String) {
    guard engine.siteControlTarget == target, let destination = URL(string: origin),
      let url = LocalhostEnvironmentGroup.switchOrigin(of: target.url, to: destination)
    else { return }
    if NSEvent.modifierFlags.contains(.option) {
      guard !store.selectedSplitIsFull, store.session.selectedSpace.selectedFavoriteID == nil,
        let id = store.openTab(url, in: store.session.selectedSpaceID, isSelected: false)
      else {
        failure = InspectorToolsL10n.string("This page cannot open another split pane.")
        return
      }
      store.addToSplit(id, beside: target.tabID, edge: .right)
    } else if !engine.navigateCurrentPage(to: url) {
      failure = ShellL10n.string("Could not complete the site action. Try again.")
      return
    }
    dismiss()
  }
}

extension LocalhostEnvironmentGroup.Label {
  var title: String {
    switch self {
    case .local: InspectorToolsL10n.string("Local")
    case .preview: InspectorToolsL10n.string("Preview")
    case .staging: InspectorToolsL10n.string("Staging")
    case .prod: InspectorToolsL10n.string("Prod")
    }
  }
}
