// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import ArcusisBrowser
@testable import ShaarVerification

@Suite struct InspectorLocationSampleTests {
  @Test func aHiddenRunNeverMakesMacOSAskAboutTheLocation() {
    #expect(!InspectorPageToolsProbe.canSampleLocation(.notDetermined))
  }

  @Test func anAnsweredQuestionKeepsTheCheck() {
    #expect(InspectorPageToolsProbe.canSampleLocation(.allowed))
    #expect(InspectorPageToolsProbe.canSampleLocation(.denied))
  }
}
