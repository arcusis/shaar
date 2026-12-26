// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

// MARK: - Page

enum SettingsPageMetrics {
  /// The name of the page, without a bar below it.
  static let headingHeight: CGFloat = 46
}

/// One page of Settings: its name, an optional bar that stays in place, and a form that scrolls
/// below both.
struct SettingsPage<Bar: View, Content: View>: View {
  let section: BrowserSettingsSection
  @ViewBuilder let bar: Bar
  @ViewBuilder let content: Content
  @Environment(SettingsNavigationModel.self) private var navigation: SettingsNavigationModel?

  var body: some View {
    ScrollViewReader { rows in
      Form { content }
        .formStyle(.grouped)
        .safeAreaBar(edge: .top, spacing: 0) { heading }
        // The name has no background of its own, and rows go by below it.
        .scrollEdgeEffectStyle(.hard, for: .top)
        .task(id: navigation?.destination) {
          guard let row = navigation?.destination?.row, row.section == section else { return }
          // The page may have come up with this step, and its rows get their places after it.
          await Task.yield()
          rows.scrollTo(row, anchor: .center)
        }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var heading: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(section.title)
        .font(.title2.weight(.semibold))
        .accessibilityAddTraits(.isHeader)
        .padding(.top, 8)
        .frame(minHeight: SettingsPageMetrics.headingHeight)
      bar.padding(.bottom, 10)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 20)
  }
}

extension SettingsPage where Bar == EmptyView {
  init(section: BrowserSettingsSection, @ViewBuilder content: () -> Content) {
    self.init(section: section, bar: { EmptyView() }, content: content)
  }
}

extension View {
  /// The place that a search result for this row scrolls to and marks for a moment.
  func settingsRow(_ row: SettingsRow) -> some View { modifier(SettingsRowMark(row: row)) }

  /// Looks again when Settings opens and when the user returns to Shaar, for example from System
  /// Settings. The window keeps its views, so appearing once is not enough.
  func looksAgain(_ look: @escaping @MainActor () async -> Void) -> some View {
    modifier(SettingsLook(look: look))
  }
}

private struct SettingsLook: ViewModifier {
  let look: @MainActor () async -> Void
  @Environment(SettingsNavigationModel.self) private var navigation: SettingsNavigationModel?

  func body(content: Content) -> some View {
    content
      .task(id: navigation?.openings) { await look() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in Task { await look() } }
  }
}

private struct SettingsRowMark: ViewModifier {
  let row: SettingsRow
  @Environment(SettingsNavigationModel.self) private var navigation: SettingsNavigationModel?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isMarked = false

  func body(content: Content) -> some View {
    content
      .background {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(Color.accentColor.opacity(isMarked ? 0.22 : 0))
          .padding(.horizontal, -8)
          .padding(.vertical, -5)
      }
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: isMarked)
      .id(row)
      .task(id: navigation?.destination) {
        isMarked = navigation?.destination?.row == row
        guard isMarked else { return }
        try? await Task.sleep(for: .seconds(2))
        isMarked = false
      }
  }
}

// MARK: - Badges and pills

/// The colored tile of a page, as in System Settings.
struct SettingsSectionBadge: View {
  let section: BrowserSettingsSection
  @ScaledMetric(relativeTo: .body) private var side = 22.0

  var body: some View {
    Image(systemName: section.symbol)
      .font(.caption.weight(.semibold))
      .foregroundStyle(.white)
      .frame(width: side, height: side)
      .background(section.tint.gradient, in: .rect(cornerRadius: side * 0.27, style: .continuous))
      .accessibilityHidden(true)
  }
}

/// A state in one or two words. The symbol says the same as the color.
struct SettingsStatusPill: View {
  enum Kind {
    case active, inactive, attention

    var symbol: String {
      switch self {
      case .active: "checkmark.circle.fill"
      case .inactive: "minus.circle.fill"
      case .attention: "exclamationmark.triangle.fill"
      }
    }

    var tint: Color {
      switch self {
      case .active: .green
      case .inactive: .secondary
      case .attention: .orange
      }
    }
  }

  let text: String
  let kind: Kind

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: kind.symbol)
        .imageScale(.small)
        .foregroundStyle(kind.tint)
        .accessibilityHidden(true)
      Text(text).lineLimit(1)
    }
    .font(.callout)
    .padding(.horizontal, 9)
    .padding(.vertical, 3)
    .background(.fill.tertiary, in: .capsule)
    .fixedSize()
  }
}

/// The keys of a shortcut, drawn as keys. They keep their order in Hebrew too.
struct SettingsKeycaps: View {
  let keys: [String]
  let spokenKeys: String

  var body: some View {
    HStack(spacing: 3) {
      ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
        Text(key)
          .font(.callout.weight(.medium))
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .frame(minWidth: 22)
          .background(.fill.tertiary, in: .rect(cornerRadius: 5, style: .continuous))
          .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.separator)
          }
      }
    }
    .environment(\.layoutDirection, .leftToRight)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spokenKeys)
    .speechAlwaysIncludesPunctuation()
  }
}

// MARK: - Rows

/// Symbols differ in width. In a column of their own the names below each other start at one line.
struct SettingsLabelStyle: LabelStyle {
  @ScaledMetric(relativeTo: .body) private var iconWidth = 20.0

  func makeBody(configuration: Configuration) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      configuration.icon.frame(width: iconWidth)
      configuration.title
    }
  }
}

/// A few lines that matter, with one symbol each. Easier to scan than a paragraph below a switch.
struct SettingsNotice: View {
  struct Line: Identifiable {
    let symbol: String
    let text: String
    var id: String { text }
  }

  let lines: [Line]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(lines) { line in
        Label {
          Text(line.text).fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: line.symbol)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
      }
    }
    .labelStyle(SettingsLabelStyle())
    .font(.callout)
  }
}

/// A row that opens and closes the rows below it. Those stay rows of the form of their own; a
/// disclosure group would squeeze them into this one.
struct SettingsDisclosureRow<Content: View>: View {
  /// For VoiceOver, which also hears the state.
  let name: String
  var summary = ""
  @Binding var isOpen: Bool
  @ViewBuilder let content: Content

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 10) {
        HStack(spacing: 10) { content }.frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: isOpen ? "chevron.down" : "chevron.forward")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.tertiary)
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(name)
    .accessibilityValue(
      [summary, SettingsL10n.string(isOpen ? "Expanded" : "Collapsed")]
        .filter { !$0.isEmpty }.joined(separator: ", ")
    )
    .accessibilityAddTraits(.isButton)
    .accessibilityAction(.default, toggle)
  }

  private func toggle() { isOpen.toggle() }
}

/// A switch beside what it belongs to, without a name of its own on the screen. In a form the press
/// of VoiceOver does not reach a switch whose label is hidden, so it presses one with a label.
struct SettingsCompactSwitch: View {
  let name: String
  @Binding var isOn: Bool

  var body: some View {
    Toggle(name, isOn: $isOn)
      .labelsHidden()
      .toggleStyle(.switch)
      .accessibilityRepresentation { Toggle(name, isOn: $isOn) }
  }
}

/// One of a few choices beside each other. AppKit draws them from left to right in every language,
/// so in Hebrew they come in the opposite order.
struct SettingsSegments<Choice: Hashable>: View {
  let name: String
  let choices: [Choice]
  @Binding var selection: Choice
  let title: (Choice) -> String
  @Environment(\.layoutDirection) private var layoutDirection

  var body: some View {
    Picker(name, selection: $selection) {
      ForEach(layoutDirection == .rightToLeft ? choices.reversed() : choices, id: \.self) {
        Text(title($0)).tag($0)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
  }
}

/// Paths, addresses, hosts and origins read from left to right in every language.
struct SettingsTechnicalText: View {
  let text: String
  var truncation = Text.TruncationMode.middle

  init(_ text: String, truncation: Text.TruncationMode = .middle) {
    self.text = text
    self.truncation = truncation
  }

  var body: some View {
    Text(verbatim: text)
      .lineLimit(1)
      .truncationMode(truncation)
      .textSelection(.enabled)
      .help(text)
      .environment(\.layoutDirection, .leftToRight)
  }
}

/// A list of websites with a field for a new one.
struct SettingsHostListEditor: View {
  let hosts: [String]
  let fieldLabel: String
  let fieldIdentifier: String
  let add: (String) -> Void
  let remove: (String) -> Void
  @State private var draft = ""

  var body: some View {
    ForEach(hosts, id: \.self) { host in
      HStack {
        SettingsTechnicalText(host)
        Spacer(minLength: 8)
        SettingsRemoveButton(name: host) { remove(host) }
      }
    }
    HStack {
      TextField(fieldLabel, text: $draft, prompt: Text(verbatim: "example.com"))
        .onSubmit(addDraft)
        .accessibilityIdentifier(fieldIdentifier)
      Button(SettingsL10n.string("Add"), action: addDraft).disabled(!canAdd)
    }
  }

  private var canAdd: Bool {
    let host = SleepingTabsPolicy.hostKey(draft)
    return !host.isEmpty && !host.contains(where: \.isWhitespace) && !hosts.contains(host)
  }

  private func addDraft() {
    guard canAdd else { return }
    add(SleepingTabsPolicy.hostKey(draft))
    draft = ""
  }
}

/// Takes one entry out of a list. Its name tells VoiceOver which one.
struct SettingsRemoveButton: View {
  let name: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "minus.circle").foregroundStyle(.secondary)
    }
    .buttonStyle(.borderless)
    .help(SettingsL10n.string("Remove"))
    .accessibilityLabel(SettingsL10n.format("Remove %@", .string(name)))
  }
}

/// Looks through one list, such as the shortcuts. The search of the whole window is in the sidebar.
struct SettingsFilterField: View {
  let prompt: String
  @Binding var text: String

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      TextField(prompt, text: $text, prompt: Text(prompt))
        .labelsHidden()
        .textFieldStyle(.plain)
        .accessibilityLabel(prompt)
      if !text.isEmpty {
        Button {
          text = ""
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(SettingsL10n.string("Clear search"))
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(.fill.tertiary, in: .capsule)
  }
}

// MARK: - Profiles

/// Says which profile the settings below it belong to, and changes to another one.
struct SettingsScopeHeader: View {
  let profiles: [BrowserSettingsProfile]
  @Binding var selectedProfileID: UUID?

  private var profile: BrowserSettingsProfile? {
    profiles.first { $0.id == selectedProfileID }
  }

  var body: some View {
    HStack(spacing: 10) {
      if let profile {
        ProfileIdentityBadge(
          account: profile.accounts.identityAccount, color: profile.color.rgb,
          symbol: profile.symbol, size: 28
        )
        .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 1) {
          Text(SettingsL10n.format("Only in %@", .string(profile.name)))
            .font(.headline)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
          Text(SettingsL10n.string("Each profile has its own choices here."))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 8)
      if profiles.count > 1 {
        Picker(SettingsL10n.string("Profile"), selection: $selectedProfileID) {
          ForEach(profiles) { Text($0.name).tag(Optional($0.id)) }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier("settings.scopeProfile")
      }
    }
  }
}

// MARK: - Questions

/// The form of every question in Settings: what it is about, what happens, and the answers.
struct SettingsQuestion<Content: View, Actions: View>: View {
  let title: String
  let message: String
  @ViewBuilder let content: Content
  @ViewBuilder let actions: Actions

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(title)
        .font(.headline)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
      if !message.isEmpty {
        Text(message)
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      content
      HStack {
        Spacer()
        actions
      }
    }
    .padding(20)
    .frame(width: SettingsQuestionSize.width)
  }
}

enum SettingsQuestionSize {
  static let width: CGFloat = 400
}
