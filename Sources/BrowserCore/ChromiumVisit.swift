// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What one tab has shown in Chromium since Shaar last opened an address there.
///
/// Chromium reports a page only when it has arrived and says nothing about forms, so a page may
/// move to WebKit by itself only when no sign-in for it can be under way in the tab.
public struct ChromiumVisit: Equatable, Sendable {
  /// The page on screen.
  public private(set) var address: URL?
  /// The page before it.
  public private(set) var earlier: URL?
  private var companies: Set<String> = []
  private var isFirstOfItsCompany = false
  private var hasMoved = false

  public init() {}

  /// Shaar opens an address: typed, from a menu, or a restored or saved tab.
  public mutating func shaarOpensAddress() {
    companies = []
    hasMoved = false
  }

  /// A page opens this tab. What its own tab has shown counts here too.
  public mutating func opens(from opener: ChromiumVisit) {
    companies = opener.companies
    hasMoved = opener.hasMoved
  }

  public mutating func arrives(at url: URL) {
    if url != address {
      earlier = address
      address = url
    }
    let company = ProtectedVideoSites.companies(for: url)
    isFirstOfItsCompany = companies.isDisjoint(with: company)
    companies.formUnion(company)
  }

  /// The page moves to WebKit. It happens once for each address that Shaar opened, so two engines
  /// cannot send a tab back and forth.
  public mutating func moves() { hasMoved = true }

  /// Whether the page on screen belongs in WebKit and nothing ties it to this tab.
  public func mayMove(by rules: PageEngineRules) -> Bool {
    guard let address, isFirstOfItsCompany, !hasMoved else { return false }
    return rules.engine(for: address, navigation: .byPage(in: .chromium)) == .webKit
  }
}
