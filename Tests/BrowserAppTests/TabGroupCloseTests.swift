// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor struct TabGroupCloseTests {
  @Test func closingManyTabsSavesOnce() throws {
    var session = BrowserSession.fresh()
    for index in 0..<80 { _ = session.open(URL(string: "https://example.com/\(index)")!) }
    let kept = session.selectedSpace.tabs[40].id
    var saves = 0
    let store = BrowserStore(managedSession: session, notice: nil) { submitted, _ in
      saves += 1
      return ManagedSessionSaveResult(session: submitted, notice: nil)
    }
    var enginePasses = 0
    store.onSessionChanged = { enginePasses += 1 }

    #expect(store.closeOtherTabs(keeping: kept, in: session.selectedSpaceID) == 79)
    #expect(store.session.selectedSpace.tabs.map(\.id) == [kept])
    #expect(store.session.selectedPage?.tab.id == kept)
    #expect(saves == 1)
    #expect(enginePasses == 1)

    store.clearTodayTabs(in: session.selectedSpaceID)
    #expect(store.session.selectedSpace.tabs.isEmpty)
    #expect(saves == 2)

    // Nothing to close is nothing to save, and later changes save again.
    store.clearTodayTabs(in: session.selectedSpaceID)
    #expect(saves == 2)
    store.perform(.open(URL(string: "https://example.com/later")!))
    #expect(saves == 3)
  }
}
