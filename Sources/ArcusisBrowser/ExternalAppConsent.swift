// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct ExternalAppConsent: View {
  static let headingTraits: AccessibilityTraits = .isHeader
  let store: BrowserStore
  let request: ExternalAppRequest

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          Label(
            PanelsL10n.string(request.canOpen ? "Open in another app?" : "No app available"),
            systemImage: "app"
          )
          .font(.title2.weight(.semibold))
          .accessibilityAddTraits(Self.headingTraits)
          if let name = request.applicationName {
            Text(name).font(.headline).fixedSize(horizontal: false, vertical: true)
              .accessibilityLabel(PanelsL10n.format("Opens in %@", .string(name)))
          }
          LabeledContent(PanelsL10n.string("Website")) {
            if let origin = request.requestingOrigin {
              address(origin.absoluteString)
            } else {
              Text(PanelsL10n.string("Unknown website"))
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          if let pageOrigin {
            LabeledContent(PanelsL10n.string("Page")) { address(pageOrigin) }
          }
          LabeledContent(PanelsL10n.string("Profile")) {
            Text(profileName).fixedSize(horizontal: false, vertical: true)
          }
          LabeledContent(PanelsL10n.string("Link type")) {
            Text(request.scheme).fixedSize(horizontal: false, vertical: true)
              .environment(\.layoutDirection, .leftToRight)
          }
          if store.isPrivate && request.canOpen {
            Text(PanelsL10n.string("This link will open outside your private window."))
              .fixedSize(horizontal: false, vertical: true)
          }
          Text(
            PanelsL10n.string(
              request.canOpen
                ? "This will open one link in the selected app. This choice applies once."
                : "No compatible app is installed for this link type.")
          )
          .font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        .padding(28)
      }
      Divider()
      HStack {
        if !request.canOpen { Spacer() }
        Button(PanelsL10n.string(request.canOpen ? "Cancel" : "Close"), role: .cancel) {
          resolve(accepted: false)
        }
        .keyboardShortcut(.cancelAction)
        if request.canOpen {
          Spacer()
          Button(PanelsL10n.string("Open Once")) { resolve(accepted: true) }
            .disabled(!store.externalAppRequestIsCurrent(request))
        }
      }
      .padding(.horizontal, 28).padding(.vertical, 16)
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(width: 440)
    .frame(maxHeight: 620)
    .background(Color(nsColor: .windowBackgroundColor))
    .interactiveDismissDisabled()
  }

  private func address(_ value: String) -> some View {
    Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      .environment(\.layoutDirection, .leftToRight)
  }

  /// Identify the top-level page without displaying its path, query or fragment.
  var pageOrigin: String? {
    let page = SiteOrigin.string(for: request.pageURL)
    return page == request.requestingOrigin.flatMap(SiteOrigin.string(for:)) ? nil : page
  }

  private var profileName: String {
    store.session.profiles.first { $0.id == request.profileID }?.name
      ?? PanelsL10n.string("Unavailable profile")
  }

  func resolve(accepted: Bool) {
    guard !accepted || store.consentTakesYes else { return }
    guard case .externalApp(let presented) = store.sheet, presented == request else { return }
    store.resolveExternalApp(request.id, accepted: accepted)
  }
}
