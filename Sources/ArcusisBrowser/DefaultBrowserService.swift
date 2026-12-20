// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

@MainActor
enum DefaultBrowserService {
  private static let webSchemes = ["http", "https"]

  static func isDefault(
    application: URL = Bundle.main.bundleURL,
    handlerForURL: (URL) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) },
    bundleIdentifier: (URL) -> String? = { Bundle(url: $0)?.bundleIdentifier }
  ) -> Bool {
    guard let identifier = bundleIdentifier(application) else { return false }
    return webSchemes.allSatisfy {
      isDefault(
        forScheme: $0, identifier: identifier, handlerForURL: handlerForURL,
        bundleIdentifier: bundleIdentifier)
    }
  }

  /// macOS switches `http` and `https` together from one confirmation prompt. Skip any scheme that
  /// already resolves to this app so a redundant second LaunchServices call cannot report failure
  /// after the app became the default browser.
  static func makeDefault(
    application: URL = Bundle.main.bundleURL,
    handlerForURL: (URL) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) },
    bundleIdentifier: (URL) -> String? = { Bundle(url: $0)?.bundleIdentifier },
    setDefaultForScheme: @MainActor (URL, String) async throws -> Void = {
      try await NSWorkspace.shared.setDefaultApplication(at: $0, toOpenURLsWithScheme: $1)
    }
  ) async throws {
    let identifier = bundleIdentifier(application)
    for scheme in webSchemes {
      if let identifier,
        isDefault(
          forScheme: scheme, identifier: identifier, handlerForURL: handlerForURL,
          bundleIdentifier: bundleIdentifier)
      {
        continue
      }
      do {
        try await setDefaultForScheme(application, scheme)
      } catch {
        guard let identifier,
          isDefault(
            forScheme: scheme, identifier: identifier, handlerForURL: handlerForURL,
            bundleIdentifier: bundleIdentifier)
        else {
          throw error
        }
      }
    }
  }

  private static func isDefault(
    forScheme scheme: String,
    identifier: String,
    handlerForURL: (URL) -> URL?,
    bundleIdentifier: (URL) -> String?
  ) -> Bool {
    guard let url = URL(string: "\(scheme)://example.com"),
      let current = handlerForURL(url)
    else { return false }
    return bundleIdentifier(current) == identifier
  }
}
