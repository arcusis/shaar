// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserTestSupport
import Foundation
import Testing

@Suite struct TemporaryDefaultsTests {
  @Test func settingsAreSavedInAFolderOfTheirOwnThatGoesAway() throws {
    let folder = try withTemporaryDefaults { defaults, domain in
      defaults.set("kept", forKey: "word")
      #expect(defaults.synchronize())
      #expect(FileManager.default.fileExists(atPath: "\(domain).plist"))
      let reopened = try #require(UserDefaults(suiteName: domain))
      #expect(reopened.string(forKey: "word") == "kept")
      return URL(filePath: domain).deletingLastPathComponent()
    }
    #expect(folder.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    #expect(!FileManager.default.fileExists(atPath: folder.path))
  }
}
