// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// An ephemeral observation, scoped to the launcher. Never written to session or history.
public struct LocalhostServer: Sendable, Hashable {
  public let host: String
  public let port: Int
  public let scheme: String
  public let title: String?
  public let framework: String?
  public let runtime: String?
  public let projectName: String?
  public let gitBranch: String?

  public init(
    host: String = "localhost", port: Int, scheme: String = "http", title: String? = nil,
    framework: String? = nil, runtime: String? = nil, projectName: String? = nil,
    gitBranch: String? = nil
  ) {
    precondition(Self.isLoopback(host) && (1...65535).contains(port))
    precondition(scheme == "http" || scheme == "https")
    self.host = host == "::1" ? "[::1]" : host
    self.port = port
    self.scheme = scheme
    self.title = title
    self.framework = framework
    self.runtime = runtime
    self.projectName = projectName
    self.gitBranch = gitBranch
  }

  public var url: URL { URL(string: "\(scheme)://\(host):\(port)")! }

  private static func isLoopback(_ host: String) -> Bool {
    ["localhost", "localhost.", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
  }

  /// History supplies only port numbers. Never use a stored host or path as a probe target.
  public static func port(of url: URL) -> Int? {
    guard let port = url.port, let host = url.host(), isLoopback(host),
      NavigationInput.isWebURL(url)
    else { return nil }
    return port
  }
}
