// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The engine that shows a page.
public enum PageEngine: String, Sendable {
  case chromium, webKit
}

/// How a page comes to open an address.
public enum PageNavigation: Equatable, Sendable {
  /// Shaar opens it: a typed address, a new tab, or a restored or saved tab.
  case openedByShaar
  /// The page goes there itself: a link, a redirect, a script or a history step.
  case byPage(in: PageEngine)
  /// The page submits a form. What it sends cannot move to another engine.
  case formSubmission(in: PageEngine)
  /// A page opens it in a popup, which stays connected to that page.
  case popup(openerIn: PageEngine)
}

/// The engines the user picked for sites. A pick always wins over the built-in list.
public struct PageEngineChoices: Equatable, Sendable {
  private var engines: [String: PageEngine] = [:]

  public init() {}

  /// The engine picked for this page's service, or for its site.
  public func engine(for url: URL) -> PageEngine? {
    let service = ProtectedVideoSites.service(for: url).flatMap { engines[$0.site] }
    return service ?? ProtectedVideoSites.host(of: url).flatMap { engines[$0] }
  }

  /// Picks an engine for the page's service, or for its site when it is not a listed player.
  /// Nil returns to the built-in list. Addresses that are not web pages have no choice.
  public mutating func choose(_ engine: PageEngine?, for url: URL) {
    let site = ProtectedVideoSites.service(for: url)?.site ?? ProtectedVideoSites.host(of: url)
    guard let site else { return }
    engines[site] = engine
  }
}

/// Decides which engine shows an address.
public struct PageEngineRules: Equatable, Sendable {
  public var choices: PageEngineChoices

  public init(choices: PageEngineChoices = PageEngineChoices()) {
    self.choices = choices
  }

  public func engine(for url: URL, navigation: PageNavigation = .openedByShaar) -> PageEngine {
    switch navigation {
    case .openedByShaar, .byPage(in: .chromium): siteEngine(for: url)
    // Sign-in passes through other sites and has to come back to the same cookies.
    case .byPage(in: .webKit): .webKit
    case .formSubmission(in: let current), .popup(openerIn: let current): current
    }
  }

  private func siteEngine(for url: URL) -> PageEngine {
    if let choice = choices.engine(for: url) { return choice }
    return ProtectedVideoSites.service(for: url) == nil ? .chromium : .webKit
  }
}
