// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Observation
import SwiftUI

enum FirstRunStep: Int, CaseIterable {
  case welcome, importData, profile, power
}

/// The name, the icon and the color of the first profile. The Space that comes with it shares them.
struct FirstRunIdentity: Equatable {
  var name: String
  var symbol: String
  var color: ProfileColorChoice

  init(profile: BrowserProfile, space: BrowserSpace) {
    name = profile.name
    symbol = space.symbol
    color = ProfileColorChoice(tint: space.tint, customRGB: space.customRGB)
  }
}

/// Where setup stands and what was chosen so far. It outlives the views, so that closing the window
/// keeps the choices too.
@MainActor @Observable
final class FirstRunSetupModel {
  let location: FirstRunLocation
  /// Nil where no engine can import. Setup then has no such step.
  let browserImport: BrowserImportModel?
  private(set) var step: FirstRunStep
  var identity: FirstRunIdentity
  private(set) var isDefaultBrowser = false
  private(set) var defaultBrowserFailure: String?
  @ObservationIgnored var onFinish: () -> Void = {}
  @ObservationIgnored private let store: BrowserStore
  @ObservationIgnored private let workspace: BrowserWorkspaceStore?
  @ObservationIgnored private let profileID: UUID
  @ObservationIgnored private let spaceID: UUID
  @ObservationIgnored private var savedIdentity: FirstRunIdentity
  @ObservationIgnored private let makeDefaultBrowser: () async throws -> Void
  @ObservationIgnored private let checkDefaultBrowser: () -> Bool

  /// `workspace` is nil in previews, which have no saved profiles.
  init(
    store: BrowserStore, workspace: BrowserWorkspaceStore? = nil, location: FirstRunLocation,
    browserImport: BrowserImportModel? = nil, step: FirstRunStep = .welcome,
    makeDefaultBrowser: @escaping () async throws -> Void = {
      try await DefaultBrowserService.makeDefault()
    },
    checkDefaultBrowser: @escaping () -> Bool = { DefaultBrowserService.isDefault() }
  ) {
    self.store = store
    self.workspace = workspace
    self.location = location
    self.browserImport = browserImport
    self.step = step
    self.makeDefaultBrowser = makeDefaultBrowser
    self.checkDefaultBrowser = checkDefaultBrowser
    let space = store.session.selectedSpace
    let profile =
      store.session.profiles.first { $0.id == space.profileID }
      ?? BrowserProfile(id: space.profileID, name: space.name)
    profileID = profile.id
    spaceID = space.id
    let identity = FirstRunIdentity(profile: profile, space: space)
    self.identity = identity
    savedIdentity = identity
  }

  // MARK: - Steps

  var steps: [FirstRunStep] {
    FirstRunStep.allCases.filter { $0 != .importData || browserImport != nil }
  }

  /// From 1, for the progress.
  var stepNumber: Int { (steps.firstIndex(of: step) ?? 0) + 1 }
  var isLastStep: Bool { step == steps.last }

  func advance() {
    saveIdentity()
    guard let index = steps.firstIndex(of: step), index + 1 < steps.count else { return finish() }
    step = steps[index + 1]
  }

  func goBack() {
    saveIdentity()
    guard let index = steps.firstIndex(of: step), index > 0 else { return }
    step = steps[index - 1]
  }

  /// Closes setup from any step. The window keeps what was chosen.
  func finish() { onFinish() }

  // MARK: - The first profile

  /// Without a name the old one stays. The icon and the color count all the same.
  func saveIdentity() {
    guard identity != savedIdentity else { return }
    let typed = identity.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let isNewName = !typed.isEmpty && typed != savedIdentity.name
    if typed.isEmpty { identity.name = savedIdentity.name }
    try? workspace?.setProfileColor(
      profileID, tint: identity.color.tint, customRGB: identity.color.customRGB)
    try? workspace?.setProfileSymbol(profileID, symbol: identity.symbol)
    if isNewName { try? workspace?.renameProfile(profileID, name: typed) }
    guard let space = store.session.spaces.first(where: { $0.id == spaceID }) else { return }
    _ = store.updateSpace(
      spaceID, name: isNewName ? typed : space.name, tint: identity.color.tint ?? space.tint,
      customRGB: identity.color.customRGB, symbol: identity.symbol)
    savedIdentity = identity
  }

  // MARK: - Default browser

  func refreshDefaultBrowser() {
    isDefaultBrowser = checkDefaultBrowser()
    if isDefaultBrowser { defaultBrowserFailure = nil }
  }

  func becomeDefaultBrowser() async {
    do {
      try await makeDefaultBrowser()
      defaultBrowserFailure = nil
    } catch {
      defaultBrowserFailure = Self.defaultBrowserFailure()
    }
    refreshDefaultBrowser()
    if isDefaultBrowser { AccessibilityNotification.Announcement(Self.isDefaultBrowser).post() }
  }

  static var isDefaultBrowser: String {
    SettingsL10n.format("%@ is your default browser", .string(FirstRunBrand.name))
  }

  static func defaultBrowserFailure(
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.string(
      "Could not set this app as the default browser.", table: "Settings", language: language)
  }
}
