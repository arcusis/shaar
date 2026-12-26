// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Observation

enum ProfileOnboardingStep: Int, CaseIterable {
  case identity, account
}

/// Everything onboarding gathered for the one profile it creates.
struct ProfileDraft: Equatable {
  let id: UUID
  let name: String
  let color: ProfileColorChoice
  var symbol = BrowserProfile.defaultSymbol
  let accounts: [ConnectedAccount]
  let spaceID: UUID?

  var profile: BrowserProfile {
    BrowserProfile(
      id: id, name: name, tint: color.tint, customRGB: color.customRGB, symbol: symbol)
  }

  /// Creates the profile with the identity its sign-ins already used, records those accounts,
  /// and gives it the requesting Space when that Space still exists.
  @MainActor
  func create(in workspace: BrowserWorkspaceStore, preferences: BrowserPreferencesStore) throws
    -> UUID
  {
    guard !workspace.workspace.catalog.profiles.contains(where: { $0.id == id }) else {
      throw WorkspaceError.invalidState
    }
    let liveSpaceID = spaceID.flatMap { id in
      workspace.workspace.catalog.spaces.contains { $0.id == id } ? id : nil
    }
    try workspace.validateWritableSnapshot()
    do {
      for account in accounts { try preferences.persistAccount(account, for: id) }
      return try workspace.createProfile(profile, assigningSpace: liveSpaceID)
    } catch {
      // A failed save or profile creation leaves no account behind for a profile that never
      // existed.
      for account in accounts { preferences.removeAccount(account.provider, for: id) }
      throw error
    }
  }
}

/// Work the onboarding window hands to its host: account sign-in, creation and closing.
struct ProfileOnboardingActions {
  /// Signs the not yet created profile in; reports the account, or nil when abandoned.
  var connect: (BrowserProfile, AccountSignInOption, @escaping (ConnectedAccount?) -> Void) -> Void
  var stopConnecting: () -> Void
  var create: (ProfileDraft) throws -> UUID
  var close: (ProfileOnboardingModel.Outcome) -> Void
}

/// Drives New Profile onboarding. The profile is saved only at the end. A sign-in before that
/// already leaves data on the disk, and the host deletes it when the user cancels.
@MainActor @Observable
final class ProfileOnboardingModel {
  enum Outcome: Equatable {
    case created(UUID)
    /// `leavesData` says that a sign-in opened the storage of the profile that never came.
    case cancelled(leavesData: Bool)
  }

  let profileID = UUID()
  let spaceID: UUID?
  var name = ""
  var color = ProfileColorChoice.none
  var symbol = BrowserProfile.defaultSymbol
  private(set) var step = ProfileOnboardingStep.identity
  /// In the order the accounts were connected; the first one names the profile.
  private(set) var connectedAccounts: [ConnectedAccount] = []
  private(set) var connecting: AccountProvider?
  private(set) var outcome: Outcome?
  private(set) var failure: String?
  @ObservationIgnored private let actions: ProfileOnboardingActions
  @ObservationIgnored private var connectionID: UUID?
  @ObservationIgnored private var hasOpenedStorage = false

  init(spaceID: UUID? = nil, actions: ProfileOnboardingActions) {
    self.spaceID = spaceID
    self.actions = actions
  }

  var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  var isBusy: Bool { connecting != nil || outcome != nil }
  var canGoBack: Bool { step == .account && !isBusy }
  var canContinue: Bool { !trimmedName.isEmpty && !isBusy }

  /// An account is optional, so the second step always has a way to the end.
  func continueToNext() {
    guard canContinue else { return }
    switch step {
    case .identity: step = .account
    case .account: create()
    }
  }

  func back() {
    guard canGoBack else { return }
    failure = nil
    step = .identity
  }

  func connect(_ provider: AccountProvider) {
    connect(option: .standard(for: provider))
  }

  func connect(option: AccountSignInOption) {
    let provider = option.provider
    guard !isBusy, step == .account, !isConnected(provider), !trimmedName.isEmpty else { return }
    connecting = provider
    hasOpenedStorage = true
    let attempt = UUID()
    connectionID = attempt
    actions.connect(
      BrowserProfile(
        id: profileID, name: trimmedName, tint: color.tint, customRGB: color.customRGB,
        symbol: symbol), option
    ) {
      [weak self] account in self?.connectionFinished(provider, attempt: attempt, account: account)
    }
  }

  func cancel() {
    guard outcome == nil else { return }
    connectionID = nil
    if connecting != nil { actions.stopConnecting() }
    connecting = nil
    let outcome = Outcome.cancelled(leavesData: hasOpenedStorage)
    self.outcome = outcome
    actions.close(outcome)
  }

  private func connectionFinished(
    _ provider: AccountProvider, attempt: UUID, account: ConnectedAccount?
  ) {
    guard outcome == nil, connecting == provider, connectionID == attempt else { return }
    connectionID = nil
    connecting = nil
    if let account, account.provider == provider {
      connectedAccounts = connectedAccounts.filter { $0.provider != provider } + [account]
    }
  }

  private func isConnected(_ provider: AccountProvider) -> Bool {
    connectedAccounts.contains { $0.provider == provider }
  }

  private func create() {
    let draft = ProfileDraft(
      id: profileID, name: trimmedName, color: color, symbol: symbol,
      accounts: connectedAccounts, spaceID: spaceID)
    do {
      let id = try actions.create(draft)
      outcome = .created(id)
      actions.close(.created(id))
    } catch {
      failure = SettingsL10n.string("Could not create this profile. Try again.")
    }
  }
}
