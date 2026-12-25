// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

@MainActor
struct WorkspaceStoreSidebarImportTests {
  private let garden = ImportedSpace(
    source: .arc, id: "garden", name: "Garden", symbol: nil, color: nil, folders: [],
    pinnedTabs: [BrowserTab(url: URL(string: "https://garden.example/")!)], openTabs: [])

  @Test func anImportShowsInAllWindowsAndCanBeUndone() throws {
    let manager = try BrowserWorkspaceStore(initialSession: .fresh())
    let asking = try manager.newWindow()
    let before = manager.workspace
    let receipt = try manager.importSidebar(
      [
        SidebarImportPart(target: .new(name: "Studio"), favorites: [], spaces: [garden])
      ], arrivingIn: asking)

    #expect(manager.stores.values.filter { $0.session.selectedSpace.name == "Garden" }.count == 1)
    #expect(manager.stores.count == 2)
    #expect(manager.stores.values.allSatisfy { $0.session.spaces.last?.name == "Garden" })

    let emptyProfiles = try manager.undoSidebarImport(receipt)
    #expect(emptyProfiles == receipt.profileIDs)
    #expect(manager.workspace.catalog.spaces == before.catalog.spaces)
    #expect(
      manager.stores[asking]?.session.selectedSpaceID
        == before.window(asking)?.session.selectedSpaceID)
    #expect(manager.stores.values.allSatisfy { $0.session.spaces.count == 2 })
  }

  @Test func anEmptyImportChangesNothing() throws {
    let manager = try BrowserWorkspaceStore(initialSession: .fresh())
    let before = manager.workspace
    #expect(try manager.importSidebar([]).isEmpty)
    #expect(manager.workspace == before)
  }
}
