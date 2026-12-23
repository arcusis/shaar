// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
import WebKit

@testable import ArcusisBrowser

@MainActor
struct WebKitPrivateInterfaceTests {
  /// A macOS update can remove the calls. A plain object has none of them, and an unknown one would end the test.
  @Test func missingCallsAreLeftOut() {
    WebKitPrivateInterface.setMuted(true, for: NSObject())
    WebKitPrivateInterface.allowPictureInPicture(in: NSObject())
  }

  @Test(.enabled { await WebKitPrivateInterface.canMute })
  func mutingChangesOnlyTheSoundOfThePage() {
    let view = WKWebView()
    WebKitPrivateInterface.setMuted(true, for: view)
    #expect(view.value(forKey: "_mediaMutedState") as? UInt == 1)
    WebKitPrivateInterface.setMuted(false, for: view)
    #expect(view.value(forKey: "_mediaMutedState") as? UInt == 0)
  }
}
