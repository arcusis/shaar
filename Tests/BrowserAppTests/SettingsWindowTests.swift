// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// The window of Settings and how it moves between its pages. It never comes on a screen.
@Suite(.serialized, .keyboardTurn) @MainActor
struct SettingsWindowTests {
  private func controller(profiles count: Int = 2) throws -> BrowserSettingsController {
    BrowserSettingsController(
      workspace: try SettingsFixture.workspace(profiles: SettingsFixture.profiles(count)),
      preferences: BrowserPreferencesStore(), presentation: .hiddenProbe)
  }

  @Test func theWindowHasTheChromeOfTheBrowser() throws {
    let controller = try controller()
    controller.show()
    let window = try #require(controller.window)
    defer { controller.close() }

    #expect(window.styleMask.contains(.fullSizeContentView) && window.titlebarAppearsTransparent)
    #expect(window.frame.size == NSSize(width: 860, height: 640))
    #expect(window.minSize == NSSize(width: 780, height: 560))
    #expect(window.title == SettingsL10n.string("Settings"), "Its name in Mission Control")
    #expect(window.titleVisibility == .hidden)
  }

  @Test func showingItAgainKeepsTheViews() throws {
    let controller = try controller()
    controller.show()
    let content = try #require(controller.window?.contentView)
    controller.show(section: .privacy)
    controller.showClearHistory(for: nil)
    controller.close()
    controller.show()
    #expect(controller.window?.contentView === content)
    controller.close()
  }

  @Test func withoutASectionItOpensWhereItWasLeft() throws {
    let controller = try controller()
    let navigation = controller.state.navigation
    controller.show()
    #expect(navigation.section == .general)
    navigation.show(.developer)
    navigation.query = "theme"
    controller.close()
    #expect(navigation.query.isEmpty, "The search ends with the window")

    controller.show()
    #expect(navigation.section == .developer && navigation.openings == 2)
    controller.showHistorySettings(for: nil)
    #expect(navigation.section == .privacy && !navigation.asksToClearHistory)
    controller.showClearHistory(for: nil)
    #expect(navigation.asksToClearHistory)
    controller.close()
    #expect(!navigation.asksToClearHistory)
  }

  @Test func theFirstProfileStandsInForNoneAndForADeletedOne() throws {
    let controller = try controller(profiles: 3)
    let ids = controller.profiles.map(\.id)
    controller.show(for: nil)
    #expect(controller.selectedProfileID == ids[0])
    controller.show(for: ids[2])
    controller.show(for: nil)
    #expect(controller.selectedProfileID == ids[2], "It keeps the chosen one")
    #expect(!controller.selectProfile(UUID()))
    try controller.state.workspace.deleteProfile(ids[2], movingSpacesTo: ids[0])
    #expect(controller.selectedProfileID == ids[0])
    controller.close()
  }

  @Test func commandFGoesToTheSearch() throws {
    let controller = try controller()
    controller.show()
    defer { controller.close() }
    let window = try #require(controller.window)
    let host = try #require(window.contentView)
    host.layoutSubtreeIfNeeded()
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "f",
        charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))

    #expect(window.performKeyEquivalent(with: event))
    for _ in 0..<10 where !(window.firstResponder is NSTextView) {
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    let editor = try #require(window.firstResponder as? NSTextView)
    #expect(editor.isFieldEditor)
  }
}

@Suite(.serialized, .keyboardTurn) @MainActor
struct SettingsShellTests {
  private func open(
    _ state: BrowserSettingsState, size: CGSize = SettingsWindowShell.size,
    direction: LayoutDirection = .leftToRight
  ) -> UnseenPage {
    UnseenPage(
      BrowserSettingsView(state: state).environment(\.layoutDirection, direction), size: size)
  }

  @Test func theSidebarHasEveryPageUnderItsKnownName() throws {
    let state = try SettingsFixture.state()
    let page = open(state)
    defer { page.close() }
    let identifiers = page.listRows.flatMap { $0 }.compactMap(\.identifier).filter { !$0.isEmpty }
    #expect(
      identifiers
        == BrowserSettingsSection.Group.allCases.flatMap(\.sections).map {
          "settings.section.\($0.rawValue)"
        })
    #expect(identifiers.count == BrowserSettingsSection.allCases.count)
    let tints = BrowserSettingsSection.allCases.map { NSColor($0.tint).usingColorSpace(.sRGB) }
    #expect(Set(tints).count == tints.count, "No two pages share a color")
  }

  @Test func aRowOfTheSidebarOpensItsPage() throws {
    let state = try SettingsFixture.state()
    let page = open(state)
    defer { page.close() }
    for section in BrowserSettingsSection.allCases where section != .general {
      page.selectListRow("settings.section.\(section.rawValue)")
      #expect(state.navigation.section == section)
      let title = page.elements.first {
        $0.role?.rawValue == "AXHeading" && $0.text == section.title
      }
      #expect(title != nil, "\(section) has no heading")
    }
  }

  @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
  func thePageHasEnoughRoomInTheSmallestWindow(direction: LayoutDirection) throws {
    let state = try SettingsFixture.fullState(profiles: 15)
    let size = SettingsWindowShell.minimumSize
    for section in BrowserSettingsSection.allCases {
      state.navigation.show(section)
      let page = open(state, size: size, direction: direction)
      defer { page.close() }
      // A wider host also moves the RTL sidebar, making the measured room look large enough.
      #expect(page.host.bounds.width == size.width, "\(section)")
      let split = try #require(page.host.firstDescendant(of: NSSplitView.self))
      let sidebar = try #require(split.arrangedSubviews.map(\.frame).min { $0.width < $1.width })
      #expect(sidebar.width == SettingsWindowShell.sidebarWidth)
      #expect((sidebar.minX > 0) == (direction == .rightToLeft))
      let room =
        direction == .leftToRight
        ? sidebar.maxX...size.width : 0...sidebar.minX
      #expect(room.upperBound - room.lowerBound >= SettingsWindowShell.minimumPageWidth)
      // The strip of the profiles scrolls sideways, so its chips may lie outside.
      let names = Set(state.profiles.map(\.name))
      for element in page.elements
      where element.role == .staticText && !element.text.isEmpty && !names.contains(element.text) {
        #expect(
          element.frame.minX >= room.lowerBound - 1 && element.frame.maxX <= room.upperBound + 1,
          "\(section): \(element.text) at \(element.frame)")
      }
    }
  }

  @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
  func shortcutControlsFitTheNarrowestPage(direction: LayoutDirection) {
    let width = SettingsWindowShell.minimumPageWidth
    let page = UnseenPage(
      SettingsShortcutsPane().environment(\.layoutDirection, direction),
      size: CGSize(width: width, height: SettingsWindowShell.minimumSize.height))
    defer { page.close() }

    #expect(page.host.bounds.width == width)
    #expect(page.names("Command T"))
    // Keycaps and the topic filter have accessibility roles other than static text.
    for element in page.elements where !element.text.isEmpty {
      #expect(
        element.frame.minX >= -1 && element.frame.maxX <= width + 1,
        "\(element.text) at \(element.frame)")
    }
  }

  @Test func theSearchShowsItsResultsInThePlaceOfThePages() throws {
    let state = try SettingsFixture.state()
    let page = open(state)
    defer { page.close() }
    state.navigation.query = "vscode"
    page.settle()
    #expect(
      page.listRows.flatMap { $0 }.contains { $0.identifier == "settings.search.sourceEditor" })

    page.selectListRow("settings.search.sourceEditor")
    #expect(state.navigation.section == .developer)
    #expect(state.navigation.destination?.row == .sourceEditor)
    #expect(state.navigation.query == "vscode", "The next result is one key away")

    state.navigation.query = "zebra"
    page.settle()
    #expect(page.listRows.isEmpty)
    state.navigation.show(.general)
    page.settle()
    #expect(page.listRows.count > BrowserSettingsSection.allCases.count, "Pages and group names")
  }

  /// The row of a result can lie far below the edge of the window.
  @Test func aResultScrollsToItsRow() async throws {
    let state = try SettingsFixture.fullState()
    state.navigation.show(.appearance)
    let page = open(state, size: SettingsWindowShell.minimumSize)
    defer { page.close() }
    for (row, identifier) in [
      (SettingsRow.protectedVideo, "settings.protectedVideo"),
      (.autofill, "settings.offerToSaveCardsAndAddresses"),
      (.neverSleepingSites, "settings-never-sleep-hosts"),
    ] {
      state.navigation.show(row)
      var isVisible = false
      let deadline = ContinuousClock.now + .seconds(10)
      var looks = 0
      while !isVisible && (looks < 40 || ContinuousClock.now < deadline) {
        looks += 1
        await Task.yield()
        page.settle()
        isVisible = page.element(identifier).map { page.host.bounds.contains($0.frame) } ?? false
      }
      #expect(isVisible, "\(row) at \(String(describing: page.element(identifier)?.frame))")
    }
  }
}
