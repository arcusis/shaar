// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Whether websites may save cookies and data in private windows. All of it is in memory only and
/// ends with the last private window of a profile. On until the user chooses to block it.
public enum PrivateWindowPreferences {
  public static let keepsSiteDataKey = "settingsPrivateWindowsKeepSiteData"

  public static func keepsSiteData(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: keepsSiteDataKey) as? Bool ?? true
  }
}
