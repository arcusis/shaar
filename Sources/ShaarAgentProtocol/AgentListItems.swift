// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The items that one answer of the user covers: one kind of element in one list of one site. A
/// yes for the rows of an inbox says nothing about the options of a sharing menu.
public struct AgentListItems: Hashable, Sendable {
  public enum Kind: String, Codable, CaseIterable, Sendable {
    case row, option, link
  }

  public let site: String
  public let kind: Kind
  /// The name the page gives the list. A number in it is left out, because "Inbox, 24 unread" stays
  /// the same list when a mail was read.
  public let listName: String

  /// `nil` for a list without a name. A yes for it would count for every such list of the site.
  public init?(site: String, kind: Kind, listName: String?) {
    let words = AgentSensitiveActionClassifier.normalizeForMatching(listName ?? "")
      .split { !$0.isLetter }
    guard !words.isEmpty else { return nil }
    self.site = site.lowercased()
    self.kind = kind
    self.listName = words.joined(separator: " ")
  }
}

extension AgentListItems.Kind {
  private static let byRole: [String: Self] = [
    "row": .row, "listitem": .row, "option": .option, "link": .link,
  ]
  private static let byTag: [String: Self] = [
    "tr": .row, "li": .row, "option": .option, "a": .link,
  ]

  /// `nil` for an element that is no item of a list. The tag counts only without a role.
  init?(_ element: AgentElementDescriptor) {
    let role = element.normalizedRole ?? ""
    let kind = role.isEmpty ? Self.byTag[element.normalizedTag] : Self.byRole[role]
    guard let kind else { return nil }
    self = kind
  }
}
