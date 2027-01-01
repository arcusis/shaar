// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

enum ProfilePrivacyAccessibility {
  static func loadingPermissionsLabel(language: BrowserLanguage = .currentLaunchLanguage) -> String
  {
    BrowserLocalization.string("Loading site permissions", table: "Settings", language: language)
  }

  static func progressLabel(for busyMessage: String?) -> String {
    busyMessage ?? loadingPermissionsLabel()
  }
}

/// One value for the question, its button and what is cleared, so they always belong together.
enum WebsiteDataClearing {
  case siteData, cache

  var question: String {
    self == .siteData ? "Clear site data for this profile?" : "Clear cache for this profile?"
  }
  var button: String { self == .siteData ? "Clear Site Data" : "Clear Cache" }

  @MainActor func start(in model: ProfilePrivacyModel) async {
    await model.clear(siteData: self == .siteData)
  }
}

struct ProfilePrivacySections: View {
  @Environment(SettingsNavigationModel.self) private var navigation: SettingsNavigationModel?
  @State private var model: ProfilePrivacyModel
  @State private var clearing: WebsiteDataClearing?
  @State private var resettingOrigin: String?
  @State private var expandedSites: Set<String> = []
  @State private var siteQuery = ""

  init(profileID: UUID, backend: any ProfileSettingsBackend) {
    _model = State(initialValue: ProfilePrivacyModel(profileID: profileID, backend: backend))
  }

  init(model: ProfilePrivacyModel, expandedSites: Set<String> = []) {
    _model = State(initialValue: model)
    _expandedSites = State(initialValue: expandedSites)
  }

  var body: some View {
    websiteData
    thirdPartyCookies
    sitePermissions
  }

  // MARK: Website data

  private var websiteData: some View {
    Section {
      LabeledContent(SettingsL10n.string("Cookies and Site Data")) {
        Button(SettingsL10n.string("Clear Site Data…")) { clearing = .siteData }
          .accessibilityIdentifier("settings.clearSiteData")
      }
      .task(id: navigation?.openings) { await model.load() }
      .confirmationDialog(
        clearing.map { SettingsL10n.string($0.question) } ?? "",
        isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
        presenting: clearing
      ) { chosen in
        Button(SettingsL10n.string(chosen.button), role: .destructive) {
          Task { await chosen.start(in: model) }
        }
      }
      LabeledContent(SettingsL10n.string("Cached Files")) {
        Button(SettingsL10n.string("Clear Cache…")) { clearing = .cache }
          .accessibilityIdentifier("settings.clearCache")
      }
      status(of: .websiteData)
    } header: {
      Text(SettingsL10n.string("Website Data")).settingsRow(.websiteData)
    } footer: {
      Text(
        SettingsL10n.string(
          "Only the selected profile is affected. Clearing site data signs you out of websites. Cache clearing keeps your sign-ins."
        ))
    }
    .disabled(model.progress[.websiteData] != nil)
  }

  // MARK: Cookies

  var cookieExceptionNotice: String? {
    guard model.cookiesBlocked == true else { return nil }
    return SettingsL10n.string(
      "Microsoft Teams may use cookies from Microsoft's own sites, because it needs them to stay signed in."
    )
  }

  private var thirdPartyCookies: some View {
    Section {
      if let blocked = model.cookiesBlocked {
        Toggle(
          SettingsL10n.string("Block Third-Party Cookies"),
          isOn: Binding(
            get: { blocked },
            set: { value in Task { await model.setCookiesBlocked(value) } })
        )
        .disabled(model.cookiesManaged || model.progress[.cookies] != nil)
      } else {
        LabeledContent(
          SettingsL10n.string("Block Third-Party Cookies"),
          value: SettingsL10n.string("Unavailable in this engine"))
      }
      status(of: .cookies)
    } header: {
      Text(SettingsL10n.string("Cookies")).settingsRow(.thirdPartyCookies)
    } footer: {
      if let cookieExceptionNotice {
        Text(cookieExceptionNotice)
      }
      if model.cookiesManaged {
        Text(SettingsL10n.string("This cookie policy is managed by your organization."))
      } else if model.cookiesBlocked == nil {
        Text(
          SettingsL10n.string(
            "This engine cannot read or change the third-party cookie policy. Your cookie policy has not been changed."
          ))
      }
    }
  }

  // MARK: Permissions

  private var foundSites: [ProfilePermissionSite] {
    let query = siteQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return model.sites }
    return model.sites.filter { site in
      site.id.localizedStandardContains(query)
        || site.permissions.contains { $0.title.localizedStandardContains(query) }
    }
  }

  private var sitePermissions: some View {
    Section {
      HStack {
        if model.sites.count > 1 {
          SettingsFilterField(
            prompt: SettingsL10n.string("Search websites and permissions"), text: $siteQuery)
        } else {
          Spacer()
        }
        Button(SettingsL10n.string("Refresh")) { Task { await model.load() } }
      }
      .confirmationDialog(
        SettingsL10n.string("Reset this site's permissions?"),
        isPresented: Binding(
          get: { resettingOrigin != nil }, set: { if !$0 { resettingOrigin = nil } }),
        presenting: resettingOrigin
      ) { origin in
        Button(SettingsL10n.string("Reset Permissions"), role: .destructive) {
          Task { await model.resetPermissions(origin: origin) }
        }
      } message: { origin in
        Text(verbatim: origin).environment(\.layoutDirection, .leftToRight)
      }
      status(of: .permissions)
      if model.loaded && model.sites.isEmpty {
        Text(SettingsL10n.string("No site permission exceptions found."))
          .foregroundStyle(.secondary)
      } else if !model.sites.isEmpty && foundSites.isEmpty {
        Text(SettingsL10n.format("No websites match \"%@\".", .string(siteQuery)))
          .foregroundStyle(.secondary)
      }
      ForEach(foundSites, content: row)
    } header: {
      Text(SettingsL10n.string("Site Permissions")).settingsRow(.sitePermissions)
    } footer: {
      Text(
        SettingsL10n.string(
          "Review site exceptions for this profile. Resetting removes saved choices and restores defaults. Wildcard and managed rules are not listed by this engine."
        ))
    }
  }

  @ViewBuilder
  private func row(_ site: ProfilePermissionSite) -> some View {
    let isOpen = expandedSites.contains(site.id)
    SettingsDisclosureRow(
      name: site.id,
      isOpen: Binding(
        get: { isOpen },
        set: { if $0 { expandedSites.insert(site.id) } else { expandedSites.remove(site.id) } })
    ) {
      Text(verbatim: site.id)
        .lineLimit(1)
        .truncationMode(.middle)
        .environment(\.layoutDirection, .leftToRight)
    }
    .accessibilityIdentifier("settings.permissionSite.\(site.id)")
    if isOpen {
      Group {
        ForEach(site.permissions) { permission in
          LabeledContent(permission.title, value: permission.valueLabel)
        }
        Button(SettingsL10n.string("Reset Permissions…"), role: .destructive) {
          resettingOrigin = site.id
        }
        .disabled(model.progress[.permissions] != nil)
        .accessibilityIdentifier("settings.resetPermissions.\(site.id)")
        .accessibilityLabel(BrowserSettingsAccessibility.resetPermissionsLabel(origin: site.id))
      }
      .padding(.leading, 16)
    }
  }

  // MARK: What happens

  /// Beside the buttons that it answers.
  @ViewBuilder
  private func status(of part: ProfilePrivacyModel.Part) -> some View {
    if let progress = model.progress[part] {
      ProgressView(progress)
        .controlSize(.small)
        .accessibilityLabel(ProfilePrivacyAccessibility.progressLabel(for: progress))
    } else if let outcome = model.outcomes[part] {
      Text(outcome.text).foregroundStyle(outcome.isFailure ? .red : .secondary)
    }
  }
}
