// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What an agent has read and what the user has allowed in one session. The rules need it to see
/// that something read on one site is about to be sent to another.
public struct AgentSessionKnowledge: Equatable, Sendable {
  /// Every site the agent has read, as `https://site.example`. `nil` means that nobody kept count,
  /// and then every address or text that could carry something out needs a question.
  public var readSites: Set<String>?
  /// Sites that need no question to be opened again.
  public var allowedSites: Set<String>
  /// Lists whose items the user allowed the agent to open.
  public var allowedLists: Set<AgentListItems>

  public init(
    readSites: Set<String>?, allowedSites: Set<String> = [],
    allowedLists: Set<AgentListItems> = []
  ) {
    self.readSites = readSites.map(Self.normalized)
    self.allowedSites = Self.normalized(allowedSites)
    self.allowedLists = allowedLists
  }

  public static let unknown = AgentSessionKnowledge(readSites: nil)
  public static let nothingRead = AgentSessionKnowledge(readSites: [])

  var hasReadAnything: Bool { readSites.map { !$0.isEmpty } ?? true }

  /// `true` if the agent has read a site other than this one.
  func hasReadBeyond(_ site: String?) -> Bool {
    guard let readSites else { return true }
    return readSites.contains { $0 != site?.lowercased() }
  }

  /// `true` if the agent has read mail, a sensitive site, or an address on this Mac or in the
  /// local network.
  var hasReadPrivateSites: Bool { hasReadPrivateSites(besides: nil) }

  /// The same, without counting one site. What was read there may go back there.
  func hasReadPrivateSites(besides ownSite: String?) -> Bool {
    guard let readSites else { return true }
    return readSites.contains { site in
      guard site != ownSite?.lowercased() else { return false }
      guard let url = URL(string: site) else { return true }
      return AgentURLPolicy.isSensitiveOrigin(url)
        || AgentURLPolicy.networkScope(for: url) != .publicInternet
    }
  }

  private static func normalized(_ sites: Set<String>) -> Set<String> {
    Set(sites.map { $0.lowercased() })
  }
}
