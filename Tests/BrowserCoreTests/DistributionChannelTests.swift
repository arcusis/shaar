// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import BrowserCore

@Test func onlyDeveloperIDBuildsIncludeAnUpdater() {
  #expect(DistributionChannel.developerID.includesUpdater)
  #expect(!DistributionChannel.appStore.includesUpdater)
}

@Test func onlyDeveloperIDBuildsIncludeAIControl() {
  #expect(DistributionChannel.developerID.includesAIControl)
  #expect(!DistributionChannel.appStore.includesAIControl)
}

@Test func channelNamesMatchTheBuildEnvironmentValues() {
  #expect(DistributionChannel.developerID.rawValue == "developerid")
  #expect(DistributionChannel.appStore.rawValue == "appstore")
  #expect(DistributionChannel.allCases.count == 2)
}

@Test func compiledChannelFollowsTheAppStoreCompilationCondition() {
  #if SHAAR_APPSTORE
    #expect(DistributionChannel.current == .appStore)
  #else
    #expect(DistributionChannel.current == .developerID)
  #endif
}
