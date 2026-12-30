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
  var maxHeight = CGFloat.infinity
  let reportSiteActionFailure: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var confirmClear = false
  @State private var busy = false
  @State private var failure: String?
  @State private var personaDraft = PersonaDraft()
  @State private var environmentDraft = EnvironmentDraft()
  private let personaStore = LocalhostPersonaStore.shared

  private var personaScope: LocalhostPersonaStore.Scope? {
    LocalhostPersonaStore.Scope(target: target, isPrivate: store.isPrivate)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      PopoverFittingScroll {
        VStack(alignment: .leading, spacing: 0) {
          pageActionsSection
          Divider()
          simulationsSection
          if let scope = personaScope {
            Divider()
            PersonaControls(
              scope: scope, model: model, store: personaStore, draft: $personaDraft,
              busy: $busy, failure: $failure, refreshPersonas: { await refreshPersonas(in: scope) })
          }
          if let group = store.preferences.environmentGroup(for: target)
            ?? LocalhostEnvironmentGroup(localURL: target.url)
          {
            Divider()
            EnvironmentControls(
              group: group, engine: engine, store: store, target: target,
              draft: $environmentDraft, failure: $failure)
          }
        }
      }
      if let message = failure ?? model.failure {
        Text(message)
          .font(.caption)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
          .padding([.horizontal, .bottom], 16)
      }
    }
    .disabled(busy || engine.siteControlTarget != target || model.target != target)
    .frame(width: 320)
    .frame(maxHeight: maxHeight)
    .fixedSize(horizontal: false, vertical: true)
    .task(id: target) {
      if let scope = personaScope { await refreshPersonas(in: scope) }
    }
    .confirmationDialog(
      ShellL10n.string("Clear site data for this page?"), isPresented: $confirmClear
    ) {
      Button(ShellL10n.string("Clear Site Data"), role: .destructive) {
        run { try await engine.perform(.clearSiteData, for: target) }
      }
      Button(ShellL10n.string("Cancel"), role: .cancel) {}
    }
    .confirmationDialog(
      InspectorToolsL10n.string("Delete saved persona?"),
      isPresented: Binding(
        get: { personaDraft.deleting != nil },
        set: { if !$0 { personaDraft.deleting = nil } }),
      presenting: personaDraft.deleting
    ) { persona in
      Button(InspectorToolsL10n.string("Delete"), role: .destructive) {
        guard let scope = personaScope else { return }
        deletePersona(persona, in: scope)
      }
      Button(ShellL10n.string("Cancel"), role: .cancel) {}
    }
  }

  private func refreshPersonas(in scope: LocalhostPersonaStore.Scope) async {
    do {
      personaDraft.personas = try await personaStore.personas(in: scope)
    } catch {
      failure = InspectorToolsL10n.string("Could not load saved personas.")
    }
  }

  private func deletePersona(
    _ persona: LocalhostPersonaStore.Persona, in scope: LocalhostPersonaStore.Scope
  ) {
    busy = true
    failure = nil
    Task {
      defer { busy = false }
      do {
        try await personaStore.delete(persona, in: scope)
        await refreshPersonas(in: scope)
      } catch {
        failure = InspectorToolsL10n.string(
          "Could not complete the persona action. Check the page and try again.")
      }
    }
  }

  private var headerSubtitle: String {
    let profileLabel = ShellL10n.format("%@ profile", arguments: [.string(store.profileName)])
    if let framework = engine.selectedDevelopmentPage?.detectedFramework?.rawValue {
      return "\(framework) · \(profileLabel)"
    }
    return "\(ShellL10n.string("Dev Mode")) · \(profileLabel)"
  }

  private var header: some View {
    HStack(alignment: .center, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: target.host)
          .font(.headline)
          .monospacedDigit()
          .lineLimit(1)
          .truncationMode(.middle)
          .environment(\.layoutDirection, .leftToRight)
          .accessibilityAddTraits(.isHeader)
        Text(headerSubtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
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
          .foregroundStyle(.secondary)
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .labelStyle(.iconOnly)
      .fixedSize()
    }
    .padding([.horizontal, .top], 16)
    .padding(.bottom, 10)
  }

  private var pageActionsSection: some View {
    VStack(alignment: .leading, spacing: 2) {
      DevPopoverSectionTitle(InspectorToolsL10n.string("Page actions")).padding(.bottom, 2)
      actionRow(
        title: ShellL10n.string("Hard Reload"),
        symbol: "arrow.clockwise",
        shortcut: ShortcutCatalog.displayKeys(for: .hardReload)
      ) {
        run { try await engine.perform(.hardReload, for: target) }
      }
      actionRow(
        title: InspectorToolsL10n.string("Clear Service Worker & Cache"),
        symbol: "trash"
      ) {
        run { try await model.nukeServiceWorkerAndHardReload() }
      }
      .help(
        InspectorToolsL10n.string(
          "Remove service workers and cached resources, then hard reload."))
      actionRow(
        title: InspectorToolsL10n.string("Open Inspector"),
        symbol: "scope",
        shortcut: ShortcutCatalog.displayKeys(for: .inspector)
      ) {
        dismiss()
        engine.toggleInspector(for: target)
      }
      actionRow(
        title: InspectorToolsL10n.string("Chromium DevTools"),
        symbol: "wrench.and.screwdriver",
        shortcut: ShortcutCatalog.displayKeys(for: .developerTools)
      ) {
        dismiss()
        engine.togglePublicDeveloperTools()
      }
      if !servers.isEmpty {
        localServersRow
      }
    }
    .padding(8)
  }

  private var localServersRow: some View {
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
      HStack(spacing: 10) {
        Image(systemName: "server.rack").frame(width: 20).foregroundStyle(.secondary)
        Text(
          InspectorToolsL10n.format(
            "Local Servers (%lld running)", arguments: [.integer(servers.count)])
        )
        .lineLimit(1)
        Spacer(minLength: 0)
        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .hoverRowBackground()
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
  }

  private func actionRow(
    title: String, symbol: String, shortcut: String? = nil, perform: @escaping () -> Void
  ) -> some View {
    Button(action: perform) {
      HStack(spacing: 10) {
        Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary)
        Text(title).lineLimit(1)
        Spacer(minLength: 0)
        if let shortcut, !shortcut.isEmpty {
          Text(shortcut)
            .font(.callout)
            .foregroundStyle(.secondary)
            .environment(\.layoutDirection, .leftToRight)
        }
      }
      .contentShape(Rectangle())
      .hoverRowBackground()
    }
    .buttonStyle(.plain)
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

  private var simulationsSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        DevPopoverSectionTitle(InspectorToolsL10n.string("Simulations"))
        Spacer(minLength: 0)
        Button(InspectorToolsL10n.string("Reset")) {
          model.set(DeveloperSimulation())
        }
        .buttonStyle(.plain)
        .font(.caption.weight(.medium))
        .foregroundStyle(model.hasActiveSimulation ? Color.accentColor : Color.secondary)
        .disabled(!model.hasActiveSimulation)
        .padding(.horizontal, 8)
      }
      simulationPickerRow(
        label: InspectorToolsL10n.string("Device"),
        value: model.simulation.device.popoverTitle,
        isModified: model.simulation.device != .desktop
      ) {
        Picker(InspectorToolsL10n.string("Device"), selection: binding(\.device)) {
          ForEach(DeveloperSimulation.Device.allCases, id: \.self) { device in
            Text(device.popoverTitle).tag(device)
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      }
      simulationPickerRow(
        label: InspectorToolsL10n.string("Network"),
        value: model.simulation.network.title,
        isModified: model.simulation.network != .normal
      ) {
        Picker(InspectorToolsL10n.string("Network"), selection: binding(\.network)) {
          ForEach(DeveloperSimulation.Network.allCases, id: \.self) { network in
            Text(network.title).tag(network)
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      }
      simulationPickerRow(
        label: InspectorToolsL10n.string("Appearance"),
        value: model.simulation.colorScheme.title,
        isModified: model.simulation.colorScheme != .system
      ) {
        Picker(InspectorToolsL10n.string("Appearance"), selection: binding(\.colorScheme)) {
          ForEach(DeveloperSimulation.ColorScheme.allCases, id: \.self) { scheme in
            Text(scheme.title).tag(scheme)
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      }
      simulationPickerRow(
        label: InspectorToolsL10n.string("Place & language"),
        value: placeAndLanguageSummary,
        isModified: model.simulation.location != .actual
          || model.simulation.timezone != .system
          || model.simulation.language != .system
      ) {
        Section(InspectorToolsL10n.string("Location")) {
          Picker(InspectorToolsL10n.string("Location"), selection: binding(\.location)) {
            ForEach(DeveloperSimulation.Location.allCases, id: \.self) { location in
              Text(location.popoverTitle).tag(location)
            }
          }
          .pickerStyle(.inline)
          .labelsHidden()
        }
        Section(InspectorToolsL10n.string("Timezone")) {
          Picker(InspectorToolsL10n.string("Timezone"), selection: binding(\.timezone)) {
            ForEach(DeveloperSimulation.Timezone.allCases, id: \.self) { timezone in
              Text(timezone.popoverTitle).tag(timezone)
            }
          }
          .pickerStyle(.inline)
          .labelsHidden()
        }
        Section(InspectorToolsL10n.string("Language")) {
          Picker(InspectorToolsL10n.string("Language"), selection: binding(\.language)) {
            ForEach(DeveloperSimulation.Language.allCases, id: \.self) { language in
              Text(language.popoverTitle).tag(language)
            }
          }
          .pickerStyle(.inline)
          .labelsHidden()
        }
      }
      HStack {
        Text(InspectorToolsL10n.string("Disable cache")).lineLimit(1)
        Spacer(minLength: 0)
        Toggle("", isOn: binding(\.disableCache))
          .toggleStyle(.switch)
          .controlSize(.mini)
          .labelsHidden()
          .accessibilityLabel(InspectorToolsL10n.string("Disable cache"))
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 2)
    }
    .padding(8)
  }

  private var placeAndLanguageSummary: String {
    let place =
      model.simulation.location != .actual
      ? model.simulation.location.popoverTitle
      : (model.simulation.timezone != .system
        ? model.simulation.timezone.popoverTitle
        : DeveloperSimulation.Location.actual.popoverTitle)
    return "\(place) · \(model.simulation.language.popoverTitle)"
  }

  private func simulationPickerRow<MenuContent: View>(
    label: String, value: String, isModified: Bool, @ViewBuilder content: () -> MenuContent
  ) -> some View {
    HStack {
      Text(label).lineLimit(1)
      Spacer(minLength: 8)
      Menu {
        content()
      } label: {
        HStack(spacing: 4) {
          Text(value)
            .fontWeight(isModified ? .medium : .regular)
            .lineLimit(1)
            .truncationMode(.tail)
          Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(isModified ? Color.accentColor : Color.secondary)
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .fixedSize()
      .accessibilityLabel(label)
      .accessibilityValue(value)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 2)
  }

  private func updateSimulation(_ mutate: (inout DeveloperSimulation) -> Void) {
    var next = model.simulation
    mutate(&next)
    model.set(next)
  }

  private func binding<T>(_ path: WritableKeyPath<DeveloperSimulation, T>) -> Binding<T> {
    Binding(
      get: { model.simulation[keyPath: path] },
      set: { value in updateSimulation { $0[keyPath: path] = value } })
  }
}

/// Shows popover sections without a scroll view when they fit vertically, avoiding macOS RTL
/// scroll-view edge shifts, and falls back to vertical scrolling only when constrained.
///
/// Because `ViewThatFits` evaluates both branches, `content` must not own `@State`; lift
/// interactive state (and dialogs or tasks that must survive height changes) above this container.
struct PopoverFittingScroll<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    ViewThatFits(in: .vertical) {
      content()
      ScrollView(.vertical) { content() }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
    }
  }
}

private struct DevPopoverSectionTitle: View {
  let title: String

  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title)
      .font(.caption.weight(.semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 8)
      .accessibilityAddTraits(.isHeader)
  }
}

private struct DevPopoverChip: View {
  let title: String
  var selected = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.callout.weight(selected ? .medium : .regular))
        .foregroundStyle(selected ? Color.accentColor : Color.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
          selected ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.fill.tertiary),
          in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .buttonStyle(.plain)
  }
}

private struct PersonaDraft {
  var personas: [LocalhostPersonaStore.Persona] = []
  var name = ""
  var naming = false
  var deleting: LocalhostPersonaStore.Persona?
}

private struct PersonaControls: View {
  let scope: LocalhostPersonaStore.Scope
  let model: DeveloperPageModel
  let store: LocalhostPersonaStore
  @Binding var draft: PersonaDraft
  @Binding var busy: Bool
  @Binding var failure: String?
  let refreshPersonas: @MainActor () async -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        DevPopoverSectionTitle(InspectorToolsL10n.string("Auth & Storage"))
        Spacer(minLength: 0)
        if !draft.naming {
          Button(InspectorToolsL10n.string("Save state")) { draft.naming = true }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 8)
            .accessibilityIdentifier("dev.saveState")
        }
      }
      ScrollView(.horizontal) {
        HStack(spacing: 6) {
          DevPopoverChip(title: InspectorToolsL10n.string("Logged Out")) {
            run { try await scope.restore(.init(), on: model) }
          }
          ForEach(draft.personas) { persona in
            HStack(spacing: 4) {
              DevPopoverChip(title: persona.name) {
                run {
                  let snapshot = try await store.snapshot(persona, in: scope)
                  try await scope.restore(snapshot, on: model)
                }
              }
              Button {
                draft.deleting = persona
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              .buttonStyle(.plain)
              .accessibilityLabel(
                InspectorToolsL10n.format("Delete %@", arguments: [.string(persona.name)]))
            }
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
      }
      .scrollIndicators(.never)
      .fixedSize(horizontal: false, vertical: true)
      if draft.naming {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            TextField(InspectorToolsL10n.string("Persona name"), text: $draft.name)
              .textFieldStyle(.roundedBorder)
              .controlSize(.small)
              .accessibilityIdentifier("dev.personaName")
            Button(ShellL10n.string("Cancel")) { draft.naming = false }
              .controlSize(.small)
            Button(InspectorToolsL10n.string("Save")) {
              let savedName = draft.name
              run {
                let snapshot = try await scope.capture(from: model)
                _ = try await store.save(snapshot, named: savedName, in: scope)
                draft.name = ""
                draft.naming = false
              }
            }
            .controlSize(.small)
            .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
          Text(
            InspectorToolsL10n.string(
              "Cookies and web storage are saved on this Mac without encryption.")
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
      }
    }
    .padding(8)
  }

  private func run(_ operation: @escaping @MainActor () async throws -> Void) {
    busy = true
    failure = nil
    Task {
      defer { busy = false }
      do {
        try await operation()
        await refreshPersonas()
      } catch {
        failure = InspectorToolsL10n.string(
          "Could not complete the persona action. Check the page and try again.")
      }
    }
  }
}

private struct EnvironmentDraft {
  var editing: LocalhostEnvironmentGroup.Label?
  var address = ""
}

private struct EnvironmentControls: View {
  typealias Destination = LocalhostEnvironmentGroup.Label
  let group: LocalhostEnvironmentGroup
  let engine: BrowserEngine
  let store: BrowserStore
  let target: SiteControlTarget
  @Binding var draft: EnvironmentDraft
  @Binding var failure: String?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        DevPopoverSectionTitle(InspectorToolsL10n.string("Environment"))
        Spacer(minLength: 0)
        Menu {
          ForEach(Destination.allCases.dropFirst(), id: \.self) { item in
            Button(item.title) { edit(item) }
          }
        } label: {
          Text(InspectorToolsL10n.string("Edit origins"))
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 8)
        .accessibilityIdentifier("dev.editOrigins")
      }
      HStack(spacing: 6) {
        ForEach(Destination.allCases, id: \.self) { item in
          let selected = group[item] == target.origin
          DevPopoverChip(title: item.title, selected: selected) {
            if let origin = group[item] { navigate(origin) } else { edit(item) }
          }
          .accessibilityAddTraits(selected ? .isSelected : [])
          .accessibilityValue(
            group[item].map(InspectorDetailsL10n.ltr) ?? InspectorToolsL10n.string("Set origin")
          )
          .help(
            group[item].map(InspectorDetailsL10n.ltr) ?? InspectorToolsL10n.string("Set origin"))
        }
      }
      .padding(.horizontal, 8)
      if let editing = draft.editing {
        VStack(alignment: .leading, spacing: 6) {
          TextField(editing.title, text: $draft.address, prompt: Text(verbatim: "https://…"))
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .environment(\.layoutDirection, .leftToRight)
            .monospacedDigit()
            .accessibilityIdentifier("dev.originAddress")
          HStack {
            Text(editing.title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(ShellL10n.string("Cancel")) { draft.editing = nil }.controlSize(.small)
            Button(InspectorToolsL10n.string("Save")) { save(editing) }.controlSize(.small)
          }
        }
        .padding(.horizontal, 8)
      } else {
        Text(InspectorToolsL10n.string("Option-click to open in Split View."))
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 8)
      }
    }
    .padding(8)
  }

  private func edit(_ item: Destination) {
    draft.editing = item
    draft.address = group[item] ?? ""
    failure = nil
  }

  private func save(_ item: Destination) {
    var next = group
    guard next.set(draft.address, for: item),
      store.preferences.saveEnvironmentGroup(next, for: target.profileID)
    else {
      failure =
        store.preferences.storageNotice
        ?? InspectorToolsL10n.string("Enter a unique HTTP or HTTPS origin without a path.")
      return
    }
    failure = nil
    draft.editing = nil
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

extension DeveloperSimulation.Device {
  var popoverTitle: String {
    switch self {
    case .desktop: InspectorToolsL10n.string("Desktop")
    case .phone: InspectorToolsL10n.string("Phone · 390 × 844")
    case .tablet: InspectorToolsL10n.string("Tablet · 820 × 1180")
    }
  }
}

extension DeveloperSimulation.Location {
  var popoverTitle: String {
    switch self {
    case .actual: InspectorToolsL10n.string("Actual")
    case .sanFrancisco: InspectorToolsL10n.string("San Francisco")
    case .london: InspectorToolsL10n.string("London")
    }
  }
}

extension DeveloperSimulation.Timezone {
  var popoverTitle: String {
    switch self {
    case .system: InspectorToolsL10n.string("System")
    case .newYork: InspectorToolsL10n.string("New York")
    case .tokyo: InspectorToolsL10n.string("Tokyo")
    }
  }
}

extension DeveloperSimulation.Language {
  var popoverTitle: String {
    switch self {
    case .system: InspectorToolsL10n.string("System")
    case .english: InspectorToolsL10n.string("English")
    case .french: InspectorToolsL10n.string("French")
    case .hebrew: InspectorToolsL10n.string("Hebrew")
    }
  }
}
