// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct Wave2StateSyncTests {
  @Test func deadSharedModelsArePrunedOnRegistrationAndRefresh() {
    let countBefore = ExtensionManagerModel.modelEntryCountForTesting
    let runtime = Wave2ExtensionRuntime()
    let preferences = BrowserPreferencesStore(
      fileURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
    var model: ExtensionManagerModel? = ExtensionManagerModel.shared(
      runtime: runtime, preferences: preferences, profileID: UUID())
    #expect(ExtensionManagerModel.modelEntryCountForTesting == countBefore + 1)

    model = nil
    ExtensionManagerModel.refreshInstalled()

    #expect(ExtensionManagerModel.modelEntryCountForTesting == countBefore)
  }
}

@MainActor
private final class Wave2ExtensionRuntime: ARCShaarRuntime {
  override func submitExtensionManage(
    forProfileID profileID: String, tabID: String?, payload: [String: Any],
    completion: @escaping (String?, Int) -> Void
  ) {
    completion(nil, 1)
  }
}
