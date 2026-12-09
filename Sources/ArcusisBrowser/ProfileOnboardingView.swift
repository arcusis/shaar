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

  static func stepLabel(
    stepIndex: Int, stepCount: Int, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Step %d of %d", table: "Settings", language: language,
      arguments: [.integer(stepIndex), .integer(stepCount)])
  }
}

/// One choice per step, followed by an optional account and a summary.
struct ProfileOnboardingView: View {
  let model: ProfileOnboardingModel
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let brandEmerald = Color(red: 0.16, green: 0.72, blue: 0.45)

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      OnboardingStepHeader(step: model.step, accent: Self.brandEmerald)
        .padding(.horizontal, 28)
        .padding(.top, 36)
      stepContent
        .id(model.step)
        .transition(
          reduceMotion
            ? .opacity
            : .asymmetric(
              insertion: .opacity.combined(with: .offset(y: 5)),
              removal: .opacity)
        )
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      Rectangle()
        .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08))
        .frame(height: 1)
      OnboardingFooter(model: model)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }
    .frame(minWidth: ProfileOnboardingView.size.width, minHeight: ProfileOnboardingView.size.height)
    .background(.regularMaterial)
    .animation(
      reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.88), value: model.step)
  }

  static let size = NSSize(width: 500, height: 620)

  @ViewBuilder private var stepContent: some View {
    switch model.step {
    case .name, .icon, .color:
      ProfileDetailsStep(model: model)
    case .account:
      AccountConnectStep(model: model)
    case .done:
      ProfileSummaryStep(model: model)
    }
  }
}

struct OnboardingStepHeader: View {
  static let headingTraits: AccessibilityTraits = .isHeader
  let step: ProfileOnboardingStep
  var accent: Color = .accentColor

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        ForEach(ProfileOnboardingStep.allCases, id: \.self) { item in
          let isCurrent = item == step
          let isCompleted = item.rawValue < step.rawValue
          Capsule()
            .fill(
              isCurrent
                ? accent
                : isCompleted
                  ? accent.opacity(0.45)
                  : Color.secondary.opacity(0.22)
            )
            .frame(width: isCurrent ? 28 : 10, height: 4)
        }
        Spacer()
      }
      .accessibilityRepresentation {
        ProgressView(
          value: Double(step.rawValue + 1), total: Double(ProfileOnboardingStep.allCases.count)
        )
        .accessibilityLabel(
          ProfileOnboardingAccessibility.stepLabel(
            stepIndex: step.rawValue + 1, stepCount: ProfileOnboardingStep.allCases.count))
      }
      Text(
        ProfileOnboardingAccessibility.stepLabel(
          stepIndex: step.rawValue + 1, stepCount: ProfileOnboardingStep.allCases.count)
      )
      .font(.caption.weight(.medium))
      .foregroundStyle(.secondary)
      .accessibilityHidden(true)
      Text(step.title)
        .font(.system(size: 24, weight: .semibold))
        .tracking(-0.3)
        .accessibilityAddTraits(Self.headingTraits)
    }
  }
}

private struct ProfileDetailsStep: View {
  @Bindable var model: ProfileOnboardingModel
  @FocusState private var nameFocused: Bool
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(
        SettingsL10n.string("A profile keeps its own sign-ins, cookies, history and extensions.")
      )
      .font(.body)
      .foregroundStyle(.secondary)
      HStack(spacing: 14) {
        ProfileBadge(color: model.color.rgb, symbol: model.symbol, size: 48)
        Text(model.trimmedName)
          .font(.headline)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(12)
      .background(
        colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035),
        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(
            colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07),
            lineWidth: 1)
      )
      switch model.step {
      case .name:
        TextField(SettingsL10n.string("Profile name"), text: $model.name)
          .textFieldStyle(.plain)
          .font(.system(size: 15))
          .padding(.horizontal, 14)
          .padding(.vertical, 11)
          .background(
            colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.25)
          )
          .accessibilityLabel(SettingsL10n.string("Profile name"))
          .focused($nameFocused)
          .onSubmit { model.continueToNext() }
          .accessibilityIdentifier("onboarding.name")
      case .icon:
        SymbolPicker(symbol: $model.symbol, inline: true)
          .accessibilityLabel(SettingsL10n.string("Change Profile Icon"))
      case .color:
        ProfileColorPicker(color: $model.color)
      case .account, .done:
        EmptyView()
      }
    }
    .onAppear { nameFocused = model.step == .name }
    .onChange(of: model.step) { _, step in nameFocused = step == .name }
  }
}

private struct AccountConnectStep: View {
  let model: ProfileOnboardingModel

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(
        SettingsL10n.string(
          "One primary account per profile. For another account, create another profile.")
      )
      .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if !model.connectedAccounts.isEmpty {
        ForEach(model.connectedAccounts, id: \.provider) { account in
          ConnectedAccountRow(account: account, color: model.color.rgb)
        }
        if let provider = model.connecting {
          HStack(spacing: 10) {
            ProgressView().controlSize(.small)
              .accessibilityLabel(
                ProfileOnboardingAccessibility.signInProgressLabel(provider: provider.title))
            Text(
              ProfileOnboardingAccessibility.signInProgressLabel(provider: provider.title)
            )
            .foregroundStyle(.secondary)
          }
        } else {
          let remainingOptions = AccountSignInOption.allCases.filter {
            AccountProvider.connectable(alongside: model.connectedAccounts).contains($0.provider)
          }
          if !remainingOptions.isEmpty {
            Menu {
              ForEach(remainingOptions) { option in
                Button {
                  model.connect(option: option)
                } label: {
                  Text(SettingsL10n.format("Connect %@", .string(option.title)))
                }
              }
            } label: {
              Label(SettingsL10n.string("Add Account"), systemImage: "plus")
            }
          }
        }
      } else if let provider = model.connecting {
        HStack(spacing: 10) {
          ProgressView().controlSize(.small)
            .accessibilityLabel(
              ProfileOnboardingAccessibility.signInProgressLabel(provider: provider.title))
          Text(
            ProfileOnboardingAccessibility.signInProgressLabel(provider: provider.title)
          )
          .foregroundStyle(.secondary)
        }
      } else {
        ForEach(AccountSignInOption.allCases) { option in
          VStack(alignment: .leading, spacing: 4) {
            ProviderConnectButton(option: option) { model.connect(option: option) }
            if option.provider != .microsoft {
              Text(option.provider.onboardingDescription).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }
      Text(
        SettingsL10n.string(
          "Optional. Sign in on the provider’s own page, or connect later in Settings > Profiles."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
}

private struct ProviderConnectButton: View {
  let option: AccountSignInOption
  let action: () -> Void
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        if let logo = option.provider.logo {
          Image(nsImage: logo).resizable().frame(width: 20, height: 20)
        }
        Text(SettingsL10n.format("Connect %@", .string(option.title)))
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(.primary)
        Spacer(minLength: 0)
        Image(systemName: "chevron.right")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05),
        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .strokeBorder(
            colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
            lineWidth: 1)
      )
      .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("onboarding.connect.\(option.rawValue)")
  }
}

private struct ProfileSummaryStep: View {
  let model: ProfileOnboardingModel

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        ProfileIdentityBadge(
          account: model.stepAccount, color: model.color.rgb, symbol: model.symbol, size: 48)
        Text(model.trimmedName).font(.headline).lineLimit(1)
      }
      if model.connectedAccounts.isEmpty {
        Text(
          SettingsL10n.string(
            "No account connected. You can connect one later in Settings > Profiles.")
        )
        .foregroundStyle(.secondary)
      } else {
        ForEach(model.connectedAccounts, id: \.provider) {
          ConnectedAccountRow(account: $0, color: model.color.rgb)
        }
      }
      if let failure = model.failure {
        Text(failure).foregroundStyle(.red)
      }
    }
  }
}

private struct OnboardingFooter: View {
  let model: ProfileOnboardingModel

  var body: some View {
    HStack(spacing: 10) {
      Button(SettingsL10n.string("Cancel"), role: .cancel) { model.cancel() }
        .buttonStyle(.plain)
        .font(.callout)
        .foregroundStyle(.secondary)
        .keyboardShortcut(.cancelAction)
      Spacer()
      if model.canGoBack {
        Button(SettingsL10n.string("Back")) { model.back() }
          .buttonStyle(.bordered)
          .controlSize(.large)
      }
      if model.step == .account {
        Button(SettingsL10n.string("Skip")) { model.skip() }
          .buttonStyle(.bordered)
          .controlSize(.large)
          .disabled(!model.canSkip)
      }
      Button(primaryTitle) { model.continueToNext() }
        .buttonStyle(.borderedProminent)
        .tint(Color(red: 0.16, green: 0.72, blue: 0.45))
        .controlSize(.large)
        .keyboardShortcut(.defaultAction)
        .disabled(!model.canContinue)
    }
  }

  private var primaryTitle: String {
    SettingsL10n.string(model.step == .done ? "Create Profile" : "Continue")
  }
}

extension AccountProvider {
  fileprivate var onboardingDescription: String {
    switch self {
    case .google:
      SettingsL10n.string("Personal or Google Workspace")
    case .microsoft:
      SettingsL10n.string("Personal, work or school")
    case .apple:
      SettingsL10n.string("Apple Account and iCloud")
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
    window.title = SettingsL10n.string("New Profile")
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovableByWindowBackground = true
    window.backgroundColor = .clear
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
