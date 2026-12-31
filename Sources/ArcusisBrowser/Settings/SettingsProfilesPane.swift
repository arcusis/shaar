// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// All profiles in a strip above the page, and what belongs to the chosen one below it.
struct SettingsProfilesPane: View {
  let state: BrowserSettingsState

  static func chipLabelColor(isSelected: Bool) -> Color {
    isSelected ? .white : .primary
  }
  @State private var deletingProfile: BrowserSettingsProfile?

  var body: some View {
    SettingsPage(section: .profiles) {
      ProfileStrip(
        profiles: state.profiles, selectedProfileID: state.selectedProfileID,
        select: { state.selectProfile($0) }, add: state.onAddProfile)
    } content: {
      if let profile = state.selectedProfile {
        ProfileIdentitySettings(state: state, profile: profile).id(profile.id)
        ProfileBrowsingSettings(state: state, profile: profile)
        spaces(of: profile)
        ProfileAccountSettings(state: state, profile: profile)
        ProfileExtensionsSection(model: state.extensionManager(for: profile.id)) {
          state.navigation.showExtensionsOfProfile()
        }
        deletion(of: profile)
      }
    }
    .sheet(item: $deletingProfile) { profile in
      ProfileDeletionConfirmation(
        profile: profile, profiles: state.profiles,
        onDeleteProfile: { try await state.deleteProfile($0, movingSpacesTo: $1) },
        onDismiss: { deletingProfile = nil }
      )
      .settingsLocalization()
    }
  }

  private func spaces(of profile: BrowserSettingsProfile) -> some View {
    Section {
      if profile.spaces.isEmpty {
        Text(SettingsL10n.string("No Spaces assigned")).foregroundStyle(.secondary)
      }
      ForEach(profile.spaces) { space in
        LabeledContent {
          Button(SettingsL10n.string("Open")) { state.onOpenSpace(space.id) }
            .accessibilityLabel(BrowserSettingsAccessibility.openSpaceLabel(name: space.name))
        } label: {
          Label {
            Text(space.name)
          } icon: {
            SymbolImage(symbol: space.symbol)
          }
          .labelStyle(SettingsLabelStyle())
        }
      }
    } header: {
      Text(SettingsL10n.string("Spaces using this profile")).settingsRow(.spaces)
    }
  }

  private func deletion(of profile: BrowserSettingsProfile) -> some View {
    Section {
      Button(SettingsL10n.string("Delete Profile…"), role: .destructive) {
        deletingProfile = profile
      }
      .disabled(state.profiles.count < 2 || state.profileBackend == nil)
      .accessibilityIdentifier("settings.deleteProfile")
      .settingsRow(.profileDeletion)
    } footer: {
      if let notice = state.deletionNotice {
        Text(notice)
      } else if state.profiles.count < 2 {
        Text(SettingsL10n.string("Shaar needs at least one profile."))
      }
    }
  }
}

/// Which ends of the profile strip have more profiles past the visible edge.
/// Tracks visible item IDs rather than raw horizontal scroll offsets so LTR and RTL behave identically.
struct ProfileStripScrollState: Equatable {
  var profileIDs: [UUID] = []
  var visibleIDs: Set<UUID> = []

  var hasOverflow: Bool { canScrollLeading || canScrollTrailing }

  var canScrollLeading: Bool {
    guard let first = profileIDs.first, !visibleIDs.isEmpty else { return false }
    return !visibleIDs.contains(first)
  }

  var canScrollTrailing: Bool {
    guard let last = profileIDs.last, !visibleIDs.isEmpty else { return false }
    return !visibleIDs.contains(last)
  }

  /// Target item ID and logical anchor to advance one page backward or forward.
  func stepTarget(forward: Bool) -> (id: UUID, anchor: UnitPoint)? {
    guard !profileIDs.isEmpty else { return nil }
    let visibleIndices = profileIDs.indices.filter { visibleIDs.contains(profileIDs[$0]) }
    if forward {
      guard canScrollTrailing else { return nil }
      let lastVisible = visibleIndices.max() ?? 0
      let nextIndex = min(profileIDs.count - 1, lastVisible + 1)
      return (profileIDs[nextIndex], .leading)
    } else {
      guard canScrollLeading else { return nil }
      let firstVisible = visibleIndices.min() ?? (profileIDs.count - 1)
      let prevIndex = max(0, firstVisible - 1)
      return (profileIDs[prevIndex], .trailing)
    }
  }
}

/// Every profile one click away, however many there are. The chosen one scrolls into view.
private struct ProfileStrip: View {
  let profiles: [BrowserSettingsProfile]
  let selectedProfileID: UUID?
  let select: (UUID) -> Void
  let add: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.layoutDirection) private var layoutDirection
  @FocusState private var focusedProfileID: UUID?
  @State private var scrollState = ProfileStripScrollState()
  @State private var scrollPosition = ScrollPosition(edge: .leading)
  @State private var initialAlignAttempts = 0

  /// As wide as the space beside the strip, so a profile is gone before it meets the button.
  private static let fade: CGFloat = 10

  var body: some View {
    ScrollViewReader { strip in
      HStack(spacing: Self.fade) {
        if scrollState.hasOverflow {
          scrollStepButton(
            systemImage: "chevron.backward",
            label: SettingsL10n.string("Previous profiles"),
            identifier: "settings.profiles.scrollBackward",
            enabled: scrollState.canScrollLeading
          ) {
            stepScroll(forward: false, in: strip)
          }
        }
        ScrollView(.horizontal) {
          GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) { ForEach(profiles, content: chip) }
              .padding(.vertical, 4)
              .scrollTargetLayout()
          }
        }
        .defaultScrollAnchor(.leading)
        .scrollPosition($scrollPosition)
        .contentMargins(.horizontal, Self.fade, for: .scrollContent)
        .scrollIndicators(.never)
        .onScrollTargetVisibilityChange(idType: UUID.self, threshold: 0.9) { visibleIDs in
          scrollState = ProfileStripScrollState(
            profileIDs: profiles.map(\.id), visibleIDs: Set(visibleIDs))
          if initialAlignAttempts < 3, let firstID = profiles.first?.id,
            selectedProfileID == firstID, !visibleIDs.isEmpty
          {
            if visibleIDs.contains(firstID) {
              initialAlignAttempts = 3
            } else {
              initialAlignAttempts += 1
              DispatchQueue.main.async {
                scrollPosition.scrollTo(edge: .leading)
              }
            }
          }
        }
        .onChange(of: layoutDirection) { _, _ in
          initialAlignAttempts = 0
          if let firstID = profiles.first?.id, selectedProfileID == firstID {
            DispatchQueue.main.async {
              scrollPosition.scrollTo(edge: .leading)
            }
          }
        }
        .onChange(of: profiles.map(\.id)) { _, ids in
          scrollState.profileIDs = ids
        }
        .mask { fadingEdges }
        .padding(.horizontal, -Self.fade)
        .onChange(of: selectedProfileID, initial: true) { oldID, id in
          guard let id else { return }
          if oldID == id && id == profiles.first?.id {
            scrollPosition.scrollTo(edge: .leading)
            return
          }
          withAnimation(reduceMotion ? nil : .smooth) { strip.scrollTo(id, anchor: .center) }
        }
        .onChange(of: focusedProfileID) { _, id in
          guard let id else { return }
          withAnimation(reduceMotion ? nil : .smooth) { strip.scrollTo(id, anchor: .center) }
        }
        .onMoveCommand { direction in
          stepSelection(direction: direction)
        }
        if scrollState.hasOverflow {
          scrollStepButton(
            systemImage: "chevron.forward",
            label: SettingsL10n.string("More profiles"),
            identifier: "settings.profiles.scrollForward",
            enabled: scrollState.canScrollTrailing
          ) {
            stepScroll(forward: true, in: strip)
          }
        }
        Button(action: add) {
          Label(SettingsL10n.string("New Profile"), systemImage: "plus")
        }
        .buttonStyle(.glass)
        .fixedSize()
        .accessibilityLabel(SettingsL10n.string("Add Profile"))
        .accessibilityIdentifier("settings.addProfile")
      }
    }
  }

  private func scrollStepButton(
    systemImage: String, label: String, identifier: String, enabled: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.caption.weight(.semibold))
        .foregroundStyle(enabled ? .primary : .secondary)
        .frame(width: 14, height: 14)
    }
    .buttonStyle(.glass)
    .buttonBorderShape(.circle)
    .controlSize(.small)
    .opacity(enabled ? 1 : 0.35)
    .disabled(!enabled)
    .fixedSize()
    .accessibilityLabel(label)
    .accessibilityIdentifier(identifier)
  }

  private func stepScroll(forward: Bool, in strip: ScrollViewProxy) {
    guard let target = scrollState.stepTarget(forward: forward) else { return }
    withAnimation(reduceMotion ? nil : .smooth) {
      strip.scrollTo(target.id, anchor: target.anchor)
    }
  }

  private func stepSelection(direction: MoveCommandDirection) {
    let delta: Int
    switch (direction, layoutDirection) {
    case (.left, .leftToRight), (.right, .rightToLeft):
      delta = -1
    case (.right, .leftToRight), (.left, .rightToLeft):
      delta = 1
    default:
      return
    }
    let anchorID = focusedProfileID ?? selectedProfileID
    guard let current = profiles.firstIndex(where: { $0.id == anchorID }) else { return }
    let nextIndex = current + delta
    guard profiles.indices.contains(nextIndex) else { return }
    let nextID = profiles[nextIndex].id
    focusedProfileID = nextID
    select(nextID)
  }

  private var fadingEdges: some View {
    let fadeLeft =
      layoutDirection == .rightToLeft
      ? scrollState.canScrollTrailing : scrollState.canScrollLeading
    let fadeRight =
      layoutDirection == .rightToLeft
      ? scrollState.canScrollLeading : scrollState.canScrollTrailing
    return HStack(spacing: 0) {
      LinearGradient(
        colors: [fadeLeft ? .clear : .black, .black],
        startPoint: .leading, endPoint: .trailing
      )
      .frame(width: Self.fade)
      Rectangle()
      LinearGradient(
        colors: [.black, fadeRight ? .clear : .black],
        startPoint: .leading, endPoint: .trailing
      )
      .frame(width: Self.fade)
    }
    .environment(\.layoutDirection, .leftToRight)
  }

  @ViewBuilder
  private func chip(_ profile: BrowserSettingsProfile) -> some View {
    Group {
      if profile.id == selectedProfileID {
        button(profile).buttonStyle(.glassProminent).foregroundStyle(.white)
      } else {
        button(profile).buttonStyle(.glass)
      }
    }
    .id(profile.id)
  }

  private func button(_ profile: BrowserSettingsProfile) -> some View {
    let isSelected = profile.id == selectedProfileID
    let spaces = SettingsL10n.plural("%d Spaces", count: profile.spaces.count)
    return Button {
      select(profile.id)
    } label: {
      HStack(spacing: 8) {
        ProfileIdentityBadge(
          account: profile.accounts.identityAccount, color: profile.color.rgb,
          symbol: profile.symbol, size: 26)
        VStack(alignment: .leading, spacing: 0) {
          Text(profile.name).fontWeight(isSelected ? .semibold : .regular).lineLimit(1)
          Text(spaces).font(.caption).opacity(0.75)
        }
        .foregroundStyle(SettingsProfilesPane.chipLabelColor(isSelected: isSelected))
      }
      .frame(maxWidth: 190)
    }
    .buttonBorderShape(.capsule)
    .focused($focusedProfileID, equals: profile.id)
    .id(profile.id)
    .accessibilityLabel(profile.name)
    .accessibilityValue(spaces)
    .accessibilityAddTraits(
      BrowserSettingsAccessibility.profileSelectionTraits(isSelected: isSelected))
  }
}

/// The name, the icon and the color, which are saved as they change.
private struct ProfileIdentitySettings: View {
  let state: BrowserSettingsState
  let profile: BrowserSettingsProfile
  @State private var picksSymbol = false
  @State private var picksColor = false

  private var color: Binding<ProfileColorChoice> {
    Binding(get: { profile.color }, set: { _ = state.setProfileColor(profile.id, to: $0) })
  }

  var body: some View {
    Section {
      HStack(spacing: 14) {
        ProfileIdentityBadge(
          account: profile.accounts.identityAccount, color: profile.color.rgb,
          symbol: profile.symbol, size: 44
        )
        .accessibilityHidden(true)
        ProfileNameField(savedName: profile.name) { state.renameProfile(profile.id, name: $0) }
        SymbolPickerButton(
          symbol: Binding(
            get: { profile.symbol }, set: { _ = state.setProfileSymbol(profile.id, to: $0) }),
          isPresented: $picksSymbol,
          accessibilityLabel: SettingsL10n.string("Change Profile Icon")
        )
        .help(SettingsL10n.string("Change Profile Icon"))
      }
      .settingsRow(.profileIdentity)
      LabeledContent(SettingsL10n.string("Color")) {
        HStack(spacing: 6) {
          ProfileColorSwatches(color: color)
          Button {
            picksColor = true
          } label: {
            HStack(spacing: 5) {
              if let custom = profile.color.customRGB {
                Circle().fill(Color(spaceRGB: custom)).frame(width: 12, height: 12)
              }
              Text(SettingsL10n.string("Custom…"))
            }
          }
          .popover(isPresented: $picksColor) {
            ProfileColorPicker(color: color)
              .padding(16)
              .frame(width: 320)
              .settingsLocalization()
          }
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("settings.profileColor")
    }
  }
}

/// Saves by itself when the typing rests, when the field loses the keyboard and when the page goes.
private struct ProfileNameField: View {
  let savedName: String
  let save: (String) -> Bool
  @State private var draft: String
  @State private var failed = false
  @FocusState private var hasKeyboard: Bool

  init(savedName: String, save: @escaping (String) -> Bool) {
    self.savedName = savedName
    self.save = save
    _draft = State(initialValue: savedName)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      TextField(SettingsL10n.string("Name"), text: $draft)
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .font(.title3)
        .focused($hasKeyboard)
        .onSubmit(saveDraft)
        .accessibilityLabel(SettingsL10n.string("Profile name"))
        .accessibilityIdentifier("settings.renameProfile")
      if failed {
        Text(SettingsL10n.string("Profile could not be saved."))
          .font(.callout)
          .foregroundStyle(.red)
      }
    }
    .task(id: draft) {
      do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
      saveDraft()
    }
    .onChange(of: hasKeyboard) { _, hasKeyboard in if !hasKeyboard { finish() } }
    .onChange(of: savedName) { _, name in if !hasKeyboard { draft = name } }
    .onDisappear(perform: saveDraft)
  }

  /// A profile keeps its name when the field is left empty.
  private func finish() {
    saveDraft()
    if !ProfileNameEditPolicy.canSave(draft) { draft = savedName }
  }

  private func saveDraft() {
    let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard ProfileNameEditPolicy.canSave(draft), name != savedName else {
      failed = false
      return
    }
    failed = !save(name)
  }
}

private struct ProfileBrowsingSettings: View {
  let state: BrowserSettingsState
  let profile: BrowserSettingsProfile

  var body: some View {
    Section(SettingsL10n.string("Browsing")) {
      SearchEnginePicker(state: state, profileID: profile.id)
      if profile.canChooseDownloadDirectory {
        LabeledContent(SettingsL10n.string("Download folder")) { folder }
          .settingsRow(.downloadFolder)
        if let error = state.downloadDirectoryErrors[profile.id] {
          Text(error)
            .foregroundStyle(.red)
            .accessibilityIdentifier("settings.downloadFolder.error")
        }
      }
    }
  }

  private var folder: some View {
    VStack(alignment: .trailing, spacing: 6) {
      if let folder = profile.downloadDirectory ?? profile.defaultDownloadDirectory {
        SettingsTechnicalText((folder.path as NSString).abbreviatingWithTildeInPath)
          .foregroundStyle(.secondary)
      } else {
        Text(SettingsL10n.string("Unavailable")).foregroundStyle(.secondary)
      }
      HStack {
        if profile.downloadDirectory != nil {
          Button(SettingsL10n.string("Use Default")) {
            state.resetDownloadDirectory(for: profile.id)
          }
          .accessibilityIdentifier("settings.downloadFolder.reset")
        }
        Button(SettingsL10n.string("Choose Folder…")) {
          state.chooseDownloadDirectory(for: profile.id)
        }
        .accessibilityIdentifier("settings.downloadFolder.choose")
      }
    }
  }
}

private struct ProfileAccountSettings: View {
  let state: BrowserSettingsState
  let profile: BrowserSettingsProfile
  @State private var disconnecting: ConnectedAccount?

  var body: some View {
    let options = AccountSignInOption.connectable(alongside: profile.accounts)
    Section {
      ForEach(profile.accounts, id: \.provider) { account in
        ConnectedAccountRow(account: account, color: profile.color.rgb) { disconnect(account) }
      }
      if profile.accounts.isEmpty {
        ForEach(options, content: connectButton)
      } else if !options.isEmpty {
        Menu {
          ForEach(options) { option in
            Button(connectTitle(option)) { state.onConnectAccount(profile.id, option) }
              .accessibilityIdentifier("settings.connect.\(option.rawValue)")
          }
        } label: {
          Label(SettingsL10n.string("Add Account"), systemImage: "plus")
        }
        .accessibilityIdentifier("settings.addAccount")
      }
    } header: {
      Text(SettingsL10n.string("Accounts"))
        .settingsRow(.accounts)
        .confirmationDialog(
          SettingsL10n.string("Remove the Apple account from this profile?"),
          isPresented: Binding(
            get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }),
          titleVisibility: .visible, presenting: disconnecting
        ) { account in
          Button(SettingsL10n.string("Disconnect"), role: .destructive) {
            state.onDisconnectAccount(profile.id, account.provider)
          }
        } message: { _ in
          Text(
            SettingsL10n.string(
              "Shaar forgets the account, but icloud.com stays signed in. To sign out there too, use Sign Out on icloud.com or clear the site data of this profile."
            ))
        }
    } footer: {
      Text(
        SettingsL10n.string(
          "Sign in with the provider's own page. Gmail, Drive, Outlook, and Teams then open signed in for every Space using this profile."
        ))
    }
  }

  /// Apple has no address that signs out, so its website stays signed in and the user has to know.
  private func disconnect(_ account: ConnectedAccount) {
    if account.provider == .apple {
      disconnecting = account
    } else {
      state.onDisconnectAccount(profile.id, account.provider)
    }
  }

  private func connectButton(_ option: AccountSignInOption) -> some View {
    Button {
      state.onConnectAccount(profile.id, option)
    } label: {
      HStack(spacing: 10) {
        if let logo = option.provider.logo {
          Image(nsImage: logo).resizable().scaledToFit().frame(width: 18, height: 18)
            .accessibilityHidden(true)
        }
        Text(connectTitle(option))
        Spacer(minLength: 0)
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("settings.connect.\(option.rawValue)")
  }

  private func connectTitle(_ option: AccountSignInOption) -> String {
    SettingsL10n.format("Connect %@", .string(option.title))
  }
}

struct ConnectedAccountRow: View {
  let account: ConnectedAccount
  var color: SpaceRGBColor?
  var disconnect: (() -> Void)?

  var body: some View {
    HStack(spacing: 10) {
      ProfileIdentityBadge(account: account, color: color)
      VStack(alignment: .leading, spacing: 1) {
        if account.displayName != account.email {
          Text(account.displayName).lineLimit(1)
        } else {
          Text(account.email).lineLimit(1)
            .environment(\.layoutDirection, .leftToRight)
        }
        if account.displayName == account.email {
          Text(account.provider.title)
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else {
          Text(account.email)
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            .environment(\.layoutDirection, .leftToRight)
        }
      }
      Spacer(minLength: 0)
      if let disconnect {
        Button(SettingsL10n.string("Disconnect"), action: disconnect)
          .accessibilityLabel(
            BrowserSettingsAccessibility.disconnectAccountLabel(account: account))
      }
    }
  }
}
