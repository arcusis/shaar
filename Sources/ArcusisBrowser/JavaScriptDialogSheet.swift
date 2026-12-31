// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct JavaScriptDialogSheet: View {
  static let titleAccessibilityTraits: AccessibilityTraits = .isHeader
  let request: JavaScriptDialogRequest
  let store: BrowserStore
  @State private var input: String
  @FocusState private var promptFocused: Bool

  init(request: JavaScriptDialogRequest, store: BrowserStore) {
    self.request = request
    self.store = store
    _input = State(initialValue: request.defaultPrompt)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .center, spacing: 12) {
        siteBadge
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.title2.weight(.semibold))
            .accessibilityAddTraits(Self.titleAccessibilityTraits)
          subtitle
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(request.isUpdateRelaunch ? 2 : 1)
            .truncationMode(.middle)
        }
        Spacer(minLength: 0)
      }

      if request.kind != .beforeUnload && !request.message.isEmpty {
        ScrollView {
          Text(request.message)
            .font(.system(size: 13.5))
            .lineSpacing(3)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
        .frame(maxHeight: 220)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
          Color.primary.opacity(0.05),
          in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            .allowsHitTesting(false)
        )
      }

      if request.kind == .prompt {
        TextField("", text: $input)
          .textFieldStyle(.roundedBorder)
          .controlSize(.large)
          .focused($promptFocused)
          .onSubmit { resolve(accepted: true) }
      }

      Divider()
        .opacity(0.5)

      HStack(spacing: 10) {
        Spacer()
        if request.kind == .alert {
          Button(ShellL10n.string("OK")) { resolve(accepted: true) }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        } else {
          Button(cancelTitle, role: .cancel) { resolve(accepted: false) }
            .keyboardShortcut(.cancelAction)
            .controlSize(.large)
          Button(affirmativeTitle) { resolve(accepted: true) }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
      }
    }
    .padding(20)
    .frame(width: 400)
    .onAppear {
      if request.kind == .prompt {
        promptFocused = true
      }
    }
  }

  @ViewBuilder
  private var siteBadge: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(badgeTint.opacity(0.14))
      if request.kind != .beforeUnload, let favicon = store.favicon(forPage: request.tabID) {
        Image(nsImage: favicon)
          .resizable()
          .interpolation(.high)
          .aspectRatio(contentMode: .fit)
          .frame(width: 20, height: 20)
          .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
      } else {
        Image(systemName: badgeSymbol)
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(badgeTint)
      }
    }
    .frame(width: 38, height: 38)
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(badgeTint.opacity(0.22), lineWidth: 0.5)
    )
    .accessibilityHidden(true)
  }

  private var badgeSymbol: String {
    switch request.kind {
    case .beforeUnload: "exclamationmark.triangle.fill"
    case .alert: "bell.badge.fill"
    case .confirm: "questionmark.circle.fill"
    case .prompt: "text.cursor"
    }
  }

  private var badgeTint: Color {
    request.kind == .beforeUnload ? .orange : .accentColor
  }

  private var displayOrigin: String {
    Self.formattedOrigin(request.origin)
  }

  /// A local file and a page made by a page have no site name.
  private var hasSiteName: Bool {
    request.kind != .beforeUnload
      || URL(string: request.origin).map(NavigationInput.isWebURL) == true
  }

  private var unsavedChanges: String {
    hasSiteName
      ? ShellL10n.format("%@ may have unsaved changes.", arguments: [.string(displayOrigin)])
      : ShellL10n.string("This page may have unsaved changes.")
  }

  static func formattedOrigin(_ origin: String) -> String {
    guard let url = URL(string: origin), url.scheme?.lowercased() == "https",
      let host = url.host, !host.isEmpty
    else { return origin }
    return PageAddressField.displayHost(host, port: url.port)
  }

  private var title: String {
    if request.isUpdateRelaunch { return unsavedChanges }
    return request.kind == .beforeUnload
      ? ShellL10n.string("Leave this page?")
      : ShellL10n.string("This page says")
  }

  @ViewBuilder private var subtitle: some View {
    if request.isUpdateRelaunch {
      ShellL10n.text("Install the update and quit anyway?")
    } else if hasSiteName {
      Text(displayOrigin).environment(\.layoutDirection, .leftToRight)
    } else {
      Text(unsavedChanges)
    }
  }

  private var cancelTitle: String {
    request.isUpdateRelaunch ? ShellL10n.string("Not Now") : ShellL10n.string("Cancel")
  }

  private var affirmativeTitle: String {
    if request.isUpdateRelaunch { return ShellL10n.string("Install and Relaunch") }
    return request.kind == .beforeUnload
      ? ShellL10n.string("Leave") : ShellL10n.string("OK")
  }

  func resolve(accepted: Bool) {
    // Return can be meant for the text that somebody was just typing.
    guard !accepted || request.kind != .beforeUnload || store.consentTakesYes else { return }
    store.resolveJavaScriptDialog(
      request.id, accepted: accepted,
      input: request.kind == .prompt && accepted ? input : nil)
  }
}
