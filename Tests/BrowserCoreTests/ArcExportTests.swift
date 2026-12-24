// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import BrowserCore

struct ArcExportTests {
  @Test func headingsBecomeSpacesAndFolders() throws {
    let sidebar = try read(
      """
      # Home

      ## Favorites
      - https://mail.example/
      - https://recipes.example/week

      ## Garden
      - https://garden.example/plants

      ### Raised beds
      - https://garden.example/beds

      ## Favorites
      - https://second.example/

      # Clients

      ## Contracts
      """)
    let spaces = try #require(sidebar.profiles.first?.spaces)

    #expect(sidebar.profiles.map(\.id) == ["Default"])
    #expect(spaces.map(\.name) == ["Home", "Clients"])
    let home = spaces[0]
    #expect(home.folders.map(\.name) == ["Garden", "Raised beds", "Favorites"])
    #expect(home.folders.map(\.parentID) == [nil, home.folders[0].id, nil])
    #expect(
      home.pinnedTabs.map(\.folderID)
        == [nil, nil, home.folders[0].id, home.folders[1].id, home.folders[2].id])
    #expect(home.pinnedTabs.allSatisfy { $0.isPinned })
    #expect(home.pinnedTabs.map(\.title).prefix(2) == ["mail.example", "recipes.example/week"])
    #expect(spaces[1].folders.map(\.name) == ["Contracts"])
    #expect(sidebar.notes == ImportedSidebar.Notes())
  }

  @Test func linksWithTitlesAndOddLinesAreRead() throws {
    let sidebar = try read(
      """
      - https://before.example/
      ## Before
      # Home
      Some words
      #No heading
      #### Deep
      - [A (good) page](https://page.example/(1))
      - <https://brackets.example/>
      - not an address
      - javascript:alert(1)
      # Home
      """)
    let spaces = try #require(sidebar.profiles.first?.spaces)

    #expect(spaces.map(\.id) == ["Home #1", "Home #2"])
    #expect(spaces[0].folders.map(\.name) == ["Deep"])
    #expect(spaces[0].pinnedTabs.map(\.title) == ["A (good) page", "brackets.example"])
    #expect(spaces[0].pinnedTabs[0].url.absoluteString == "https://page.example/(1)")
    #expect(sidebar.notes.refusedAddresses == 2)
  }

  @Test func headingsDeeperThanTheLimitStayInTheLastFolder() throws {
    let limit = ImportedSidebarIntake.maximumDepth
    let headings = (2...limit + 3).map { String(repeating: "#", count: $0) + " Level \($0)" }
    let sidebar = try read(
      (["# "] + headings + ["- https://page.example/"]).joined(separator: "\n"))
    let space = try #require(sidebar.profiles.first?.spaces.first)

    #expect(space.name == BrowserLocalization.string("Untitled Space"))
    #expect(space.folders.count == limit)
    #expect(space.pinnedTabs.first?.folderID == space.folders.last?.id)
  }

  @Test func otherTextIsRefused() throws {
    #expect(throws: BrowserImport.ImportError.self) { try read("Only words\n- https://a.example/") }
    #expect(throws: BrowserImport.ImportError.self) {
      try ArcExportReader.read(Data([0xFF, 0xFE, 0x00]))
    }
  }

  @Test func spacesOverTheLimitAreLeftOutWithTheirPages() throws {
    let limit = ImportedSidebarIntake.maximumSpaces
    let text = (0...limit).map { "# S\($0)\n## F\n- https://page.example/\($0)" }
    let sidebar = try read(text.joined(separator: "\n"))

    #expect(sidebar.profiles.first?.spaces.count == limit)
    #expect(sidebar.notes.entriesOverLimit == 1)
  }

  @Test func theFileIsKnownByItsEnding() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).md")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("# Home\n- https://page.example/".utf8).write(to: file)

    #expect(try ArcSidebar.read(file).profiles.first?.spaces.map(\.name) == ["Home"])
  }

  private func read(_ text: String) throws -> ImportedSidebar {
    try ArcExportReader.read(Data(text.utf8))
  }
}
