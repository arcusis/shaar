// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

enum ProfileOnboardingAccessibility {
  static func signInProgressLabel(
    provider: String, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Finish signing in to %@ in the sign-in window.", table: "Settings", language: language,
      arguments: [.string(provider)])
  }
}

/// New Profile in two steps: who it is, and an account if the user wants one.
struct ProfileOnboardingView: View {
  static let size = NSSize(width: 560, height: 500)

  let model: ProfileOnboardingModel

  var body: some View {
    OnboardingFrame(
      step: model.step,
      progress: OnboardingProgress(
        number: model.step.rawValue + 1, count: ProfileOnboardingStep.allCases.count)
    ) {
      VStack(spacing: 0) {
        OnboardingHeading(title: title, message: message)
          .padding(.horizontal, OnboardingMetrics.margin)
        Form {
          switch model.step {
          case .identity: ProfileIdentityStep(model: model)
          case .account: ProfileAccountStep(model: model)
          }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, OnboardingMetrics.margin - 20)
      }
    } leading: {
      Button(SettingsL10n.string("Cancel"), role: .cancel, action: model.cancel)
        .keyboardShortcut(.cancelAction)
    } trailing: {
      if model.step == .account {
        Button(SettingsL10n.string("Back"), action: model.back).disabled(!model.canGoBack)
      }
      Button(primaryTitle, action: model.continueToNext)
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(!model.canContinue)
        .accessibilityIdentifier("onboarding.main")
    }
    .frame(width: Self.size.width, height: Self.size.height)
  }

  private var title: String {
    switch model.step {
    case .identity: SettingsL10n.string("New Profile")
    case .account: SettingsL10n.string("Connect an account")
    }
  }

  private var message: String {
    switch model.step {
    case .identity:
      SettingsL10n.string("A profile keeps its own sign-ins, cookies, history and extensions.")
    case .account:
      SettingsL10n.string(
        "Optional. Sign in on the provider’s own page, or connect later in Settings > Profiles.")
    }
  }

  private var primaryTitle: String {
    switch model.step {
    case .identity: SettingsL10n.string("Continue")
    case .account where model.connectedAccounts.isEmpty:
      SettingsL10n.string("Skip and Create Profile")
    case .account: SettingsL10n.string("Create Profile")
    }
  }
}

private struct ProfileIdentityStep: View {
  @Bindable var model: ProfileOnboardingModel

  var body: some View {
    Section {
      ProfileIdentityFields(
        name: $model.name, symbol: $model.symbol, color: $model.color,
        nameIdentifier: "onboarding.name", offersNoColor: true)
    }
  }
}

private struct ProfileAccountStep: View {
  let model: ProfileOnboardingModel

  var body: some View {
    Section {
      ForEach(model.connectedAccounts, id: \.provider) { account in
        ConnectedAccountRow(account: account, color: model.color.rgb)
      }
      if let provider = model.connecting { SignInProgressRow(provider: provider) }
      ForEach(AccountSignInOption.connectable(alongside: model.connectedAccounts)) { option in
        ProviderRow(option: option) { model.connect(option: option) }
          .disabled(model.isBusy)
      }
    } footer: {
      VStack(alignment: .leading, spacing: 8) {
        if let failure = model.failure { Text(failure).foregroundStyle(.red) }
        Text(
          SettingsL10n.string(
            "Each profile can connect one account per provider. For another account from the same provider, create another profile."
          )
        )
        .foregroundStyle(.secondary)
      }
      .font(.callout)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct SignInProgressRow: View {
  let provider: AccountProvider

  var body: some View {
    let label = ProfileOnboardingAccessibility.signInProgressLabel(provider: provider.title)
    HStack(spacing: 10) {
      ProgressView().controlSize(.small).accessibilityLabel(label)
      Text(label).foregroundStyle(.secondary).accessibilityHidden(true)
    }
  }
}

private struct ProviderRow: View {
  let option: AccountSignInOption
  let connect: () -> Void

  var body: some View {
    LabeledContent {
      Button(SettingsL10n.string("Connect"), action: connect)
        .accessibilityLabel(SettingsL10n.format("Connect %@", .string(option.title)))
        .accessibilityIdentifier("onboarding.connect.\(option.rawValue)")
    } label: {
      Label {
        Text(verbatim: option.title)
        if let details = option.provider.onboardingDescription { Text(details) }
      } icon: {
        if let logo = option.provider.logo {
          Image(nsImage: logo).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
        }
      }
    }
  }
}

extension AccountProvider {
  /// Microsoft has a row for each kind of account, so its title says it already.
  fileprivate var onboardingDescription: String? {
    switch self {
    case .google: SettingsL10n.string("Personal or Google Workspace")
    case .microsoft: nil
    case .apple: SettingsL10n.string("Apple Account and iCloud")
    }
  }
}

/// Hosts one onboarding in its own window; closing the window cancels it.
@MainActor
final class ProfileOnboardingWindow: NSObject, NSWindowDelegate {
  let model: ProfileOnboardingModel
  let window: NSWindow

  init(model: ProfileOnboardingModel) {
    self.model = model
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: ProfileOnboardingView.size),
      styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init()
    NativeWindowPlacement.configure(window, as: .auxiliary)
    window.title = SettingsL10n.string("New Profile")
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: ProfileOnboardingView(model: model).settingsLocalization())
    window.delegate = self
  }

  func show() {
    if !window.isVisible { window.center() }
    window.makeKeyAndOrderFront(nil)
  }

  func close() {
    window.delegate = nil
    window.orderOut(nil)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    model.cancel()
    return false
  }
}
