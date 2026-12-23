// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserTestSupport
import Testing

extension Trait where Self == ConditionTrait {
  /// For tests that play real media. CI runs every one of them.
  static var playsMedia: Self {
    .enabled(
      if: BrowserTestEnvironment.playsMedia(),
      "Plays media, which takes the sound output of this Mac. SHAAR_MEDIA_TESTS=1 runs it here.")
  }
}

@Test(arguments: [
  ([:], false),
  (["GITHUB_ACTIONS": "true"], true),
  (["SHAAR_MEDIA_TESTS": "1"], true),
  (["SHAAR_MEDIA_TESTS": "0"], false),
])
func mediaPlaysInCIAndOnRequest(environment: [String: String], plays: Bool) {
  #expect(BrowserTestEnvironment.playsMedia(in: environment) == plays)
}
