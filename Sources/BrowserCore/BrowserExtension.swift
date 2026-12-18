// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

public enum BrowserExtensionText {
  public static func sanitizedForDisplay(_ value: String) -> String {
    String(
      value.unicodeScalars.filter { scalar in
        switch scalar.value {
        case 0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x2069: false
        default: true
        }
      })
  }
}

public struct BrowserExtension: Identifiable, Equatable, Sendable {
  public let id: String
  public let name: String
  public let version: String

  public init?(id: String, name: String, version: String) {
    let displayName = BrowserExtensionText.sanitizedForDisplay(name)
    guard Self.isValidID(id),
      !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !displayName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
      displayName.utf8.count <= 1024,
      !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      version.utf8.count <= 128
    else { return nil }
    self.id = id
    self.name = displayName
    self.version = version
  }

  /// The Chrome Web Store's extension catalog, where profiles add extensions.
  public static let storeCatalogURL = URL(
    string: "https://chromewebstore.google.com/category/extensions")!

  public static func isValidID(_ id: String) -> Bool {
    id.utf8.count == 32 && id.utf8.allSatisfy { (97...112).contains($0) }
  }
}

public enum ExtensionInstallKind: String, Sendable {
  case install, permissions
  case reenable = "re-enable"
  case repair

  /// Install and repair fetch extension code; permission and re-enable requests do not.
  public var downloadsCode: Bool { self == .install || self == .repair }

  public var actionTitle: String {
    switch self {
    case .install: BrowserLocalization.string("Add extension")
    case .permissions: BrowserLocalization.string("Allow permissions")
    case .reenable: BrowserLocalization.string("Enable extension")
    case .repair: BrowserLocalization.string("Repair extension")
    }
  }
}

/// An engine-issued request is bound to the exact profile, tab, and page that requested it.
public struct ExtensionInstallRequest: Identifiable, Equatable, Sendable {
  public let id: String
  public let profileID: UUID
  public let tabID: UUID
  public let sourceURL: URL
  public let browserExtension: BrowserExtension
  public let kind: ExtensionInstallKind
  public let permissions: [String]

  public init?(
    id: String, profileID: UUID, tabID: UUID, sourceURL: URL,
    browserExtension: BrowserExtension, kind: ExtensionInstallKind, permissions: [String]
  ) {
    let displayPermissions = permissions.map(BrowserExtensionText.sanitizedForDisplay)
    guard !id.isEmpty, id.utf8.count <= 128, !browserExtension.name.isEmpty,
      browserExtension.name.utf8.count <= 1024, browserExtension.version.utf8.count <= 128,
      displayPermissions.count <= 128,
      displayPermissions.allSatisfy({ permission in
        !permission.isEmpty && permission.utf8.count <= 8192
          && !permission.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0)
          })
      }),
      displayPermissions.reduce(0, { $0 + $1.utf8.count }) <= 65536,
      NavigationInput.isWebURL(sourceURL)
        || (kind != .install && sourceURL.scheme?.lowercased() == "chrome-extension"
          && sourceURL.host?.lowercased() == browserExtension.id)
    else { return nil }
    self.id = id
    self.profileID = profileID
    self.tabID = tabID
    self.sourceURL = sourceURL
    self.browserExtension = browserExtension
    self.kind = kind
    self.permissions = displayPermissions
  }

  public func matches(_ session: BrowserSession) -> Bool {
    session.selectedSpace.profileID == profileID
      && session.selectedPage?.tab.id == tabID
      && session.selectedPage?.tab.url == sourceURL
      && session.profileID(forTabID: tabID) == profileID
  }
}
