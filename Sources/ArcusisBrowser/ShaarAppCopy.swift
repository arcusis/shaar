// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Darwin
  import Foundation
  import Security

  /// Whether an app is a copy of Shaar, so that a link into the app of somebody else stays.
  ///
  /// This prevents a mistake and is no protection: every app can claim an identifier.
  enum ShaarAppCopy {
    private static let identifiers: Set = [
      "com.arcusis.browser", "com.arcusis.browser.engine-preview",
      "com.arcusis.browser.verification",
    ]
    private static let names: Set = [
      "Shaar.app", "Shaar Engine Preview.app", "Shaar Shell.app", "Shaar Verification.app",
    ]

    /// Nobody can look into an app that is gone. Then only its name can tell.
    static func isCopy(_ app: URL, ourTeam: String?) -> Bool {
      guard !isGone(app) else { return names.contains(app.lastPathComponent) }
      return identifier(of: app).map(identifiers.contains) == true
        && isOurs(team(of: app), ourTeam: ourTeam)
    }

    /// A copy that somebody built has no team.
    static func isOurs(_ team: String?, ourTeam: String?) -> Bool {
      team == nil || team == ourTeam
    }

    private static func isGone(_ app: URL) -> Bool {
      var facts = stat()
      return stat(app.path, &facts) != 0 && [ENOENT, ENOTDIR].contains(errno)
    }

    /// Reads the file itself, because `Bundle` remembers an app that was replaced.
    private static func identifier(of app: URL) -> String? {
      guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
        let facts = try? PropertyListSerialization.propertyList(from: data, format: nil)
      else { return nil }
      return (facts as? [String: Any])?["CFBundleIdentifier"] as? String
    }

    private static func team(of app: URL) -> String? {
      var code: SecStaticCode?
      var facts: CFDictionary?
      guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
        SecCodeCopySigningInformation(
          code, SecCSFlags(rawValue: kSecCSSigningInformation), &facts) == errSecSuccess
      else { return nil }
      return (facts as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
  }
#endif
