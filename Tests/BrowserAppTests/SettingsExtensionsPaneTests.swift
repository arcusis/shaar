// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import ShaarEngineABI
import SwiftUI
import XCTest

@testable import ArcusisBrowser

/// Settings → Extensions with invented extensions and profiles. No window is on a screen.
@MainActor final class SettingsExtensionsPaneTests: XCTestCase {
  /// The room beside the sidebar in the narrowest and in the usual Settings window.
  private static let smallest = NSSize(
    width: SettingsWindowShell.minimumPageWidth, height: SettingsWindowShell.minimumSize.height)
  private static let usual = NSSize(width: 640, height: 640)

  func testTheDetailsHaveASwitchForEveryProfile() async throws {
    let page = try await Page(profiles: 3, extensions: 3, shared: 1, size: Self.usual)
    defer { page.close() }

    XCTAssertNotNil(page.view.element("settings.extensions.list"))
    XCTAssertNotNil(page.view.element("settings.extensions.allProfiles"))
    XCTAssertNotNil(page.view.element("settings.extensions.showInToolbar"))
    XCTAssertNotNil(page.view.element("settings.extensions.siteAccess"))
    XCTAssertNotNil(page.view.element("settings.extensions.remove"))
    XCTAssertEqual(
      page.view.element("settings.extensions.privateWindows")?.text,
      ExtensionDetails.privateWindowsStatusSummary())

    let second = try XCTUnwrap(page.placeSwitch("Example 1", in: "Profile 2"))
    XCTAssertTrue(second.isOn)
    page.view.press(second) { page.engine.enabled("Example 1") == [true, false, true] }

    XCTAssertEqual(page.engine.enabled("Example 1"), [true, false, true])
    let isOff = await page.settles {
      page.placeSwitch("Example 1", in: "Profile 2").map { !$0.isOn } ?? false
    }
    XCTAssertTrue(isOff)
    XCTAssertEqual(page.placeSwitch("Example 1", in: "Profile 1")?.isOn, true)
  }

  func testChoosingAnotherExtensionInTheListShowsItsDetails() async throws {
    let page = try await Page(profiles: 3, extensions: 3, shared: 1, size: Self.usual)
    defer { page.close() }

    XCTAssertNotNil(page.view.element("settings.extensions.allProfiles"))
    XCTAssertNotNil(page.view.element("settings.extensions.useInSome"))
    let rowID = "settings.extensions.row.\(ExtensionEngine.id(1))"
    let deadline = ContinuousClock.now + .seconds(5)
    while !page.view.selectListRow(rowID) {
      guard ContinuousClock.now < deadline else {
        return XCTFail("Example 2 row not in the list after 5 seconds")
      }
      try await Task.sleep(for: .milliseconds(10))
      page.view.settle()
    }
    let switched = await page.settles { page.placeSwitch("Example 2", in: "Profile 1") != nil }
    XCTAssertTrue(switched)
    XCTAssertNotNil(page.placeSwitch("Example 2", in: "Profile 1"))
    XCTAssertNil(page.view.element("settings.extensions.allProfiles"))
    XCTAssertNotNil(page.view.element("settings.extensions.useInAll"))
  }

  func testExtensionsListIsASingleKeyboardStopSystemList() async throws {
    let page = try await Page(profiles: 6, extensions: 30, shared: 12, size: Self.usual)
    defer { page.close() }

    let rowIDs = page.view.listRows.flatMap { $0 }.compactMap(\.identifier).filter {
      $0.hasPrefix("settings.extensions.row.")
    }
    XCTAssertEqual(rowIDs.count, 30)
    // Rows live inside a single NSTableView, never as 30 individual Tab-stop buttons.
    let rowButtons = page.view.elements.filter {
      $0.role == .button && ($0.identifier?.hasPrefix("settings.extensions.row.") == true)
    }
    XCTAssertTrue(
      rowButtons.isEmpty, "Expected single-stop List, found \(rowButtons.count) buttons")
  }

  func testSelectionResolutionPicksNextOrPreviousWhenCurrentDisappears() {
    let ids = ["a", "b", "c", "d"]
    // Middle item removed -> picks next.
    XCTAssertEqual(
      ExtensionListSelection.resolve(
        current: "b", previousIDs: ids, displayedIDs: ["a", "c", "d"]),
      "c")
    // Last item removed -> picks previous.
    XCTAssertEqual(
      ExtensionListSelection.resolve(
        current: "d", previousIDs: ids, displayedIDs: ["a", "b", "c"]),
      "c")
    // Search filters out middle items -> picks next surviving item.
    XCTAssertEqual(
      ExtensionListSelection.resolve(current: "b", previousIDs: ids, displayedIDs: ["a", "d"]),
      "d")
    // Search filters out trailing items -> picks previous surviving item.
    XCTAssertEqual(
      ExtensionListSelection.resolve(current: "c", previousIDs: ids, displayedIDs: ["a", "b"]),
      "b")
    // Only item removed -> nil.
    XCTAssertNil(ExtensionListSelection.resolve(current: "a", previousIDs: ["a"], displayedIDs: []))
    // Current still present -> unchanged.
    XCTAssertEqual(
      ExtensionListSelection.resolve(current: "c", previousIDs: ids, displayedIDs: ids), "c")
  }

  func testRemovingExtensionSelectsNextThenPreviousAndKeepsFocusInList() async throws {
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: Self.usual), styleMask: [.titled],
      backing: .buffered, defer: false)
    let page = try await Page(
      profiles: 1, extensions: 3, shared: 0, size: Self.usual, ownWindow: window)
    defer { page.close() }
    let model = try XCTUnwrap(page.state.installedExtensions)

    // Select middle item (Example 2), remove it via the same method as the confirmation dialog
    // button -> Example 3 (next, not Example 1) is selected.
    page.view.selectListRow("settings.extensions.row.\(ExtensionEngine.id(1))")
    let selectedSecond = await page.settles {
      page.placeSwitch("Example 2", in: "Profile 1") != nil
    }
    XCTAssertTrue(selectedSecond)

    let secondItem = try XCTUnwrap(model.extensions.first { $0.name == "Example 2" })
    model.removeEverywhere(secondItem, from: page.state.selectedProfileID)
    let removedSecond = await page.settles { !page.engine.has("Example 2") }
    XCTAssertTrue(removedSecond)
    let selectedThird = await page.settles {
      page.placeSwitch("Example 3", in: "Profile 1") != nil
    }
    XCTAssertTrue(selectedThird)
    let focusedAfterMiddle = await page.settles { window.firstResponder is NSTableView }
    XCTAssertTrue(
      focusedAfterMiddle,
      "Expected keyboard focus in extensions list, got \(String(describing: window.firstResponder))"
    )

    // Remove Example 3 (now last) -> Example 1 (previous) is selected and focus stays in the list.
    let thirdItem = try XCTUnwrap(model.extensions.first { $0.name == "Example 3" })
    model.removeEverywhere(thirdItem, from: page.state.selectedProfileID)
    let removedThird = await page.settles { !page.engine.has("Example 3") }
    XCTAssertTrue(removedThird)
    let selectedFirst = await page.settles {
      page.placeSwitch("Example 1", in: "Profile 1") != nil
    }
    XCTAssertTrue(selectedFirst)
    let focusedAfterLast = await page.settles { window.firstResponder is NSTableView }
    XCTAssertTrue(
      focusedAfterLast,
      "Expected keyboard focus in extensions list, got \(String(describing: window.firstResponder))"
    )
  }

  func testRemovingFromOneOfTwoProfilesDoesNotStealSearchFocus() async throws {
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: Self.usual), styleMask: [.titled],
      backing: .buffered, defer: false)
    let page = try await Page(
      profiles: 2, extensions: 3, shared: 0, size: Self.usual,
      names: ["Alpha", "Beta", "Gamma"], ownWindow: window)
    defer { page.close() }
    let model = try XCTUnwrap(page.state.installedExtensions)

    // Remove Alpha from Profile 1 only; Profile 2 still has it, so displayedIDs does not change.
    let alpha = try XCTUnwrap(model.extensions.first { $0.name == "Alpha" })
    model.remove(alpha, from: page.engine.profileIDs[0])
    let removedFromFirst = await page.settles {
      page.placeSwitch("Alpha", in: "Profile 1") == nil
        && page.placeSwitch("Alpha", in: "Profile 2") != nil
    }
    XCTAssertTrue(removedFromFirst)

    // Type two letters in search and verify focus stays in the search field editor after each.
    page.view.type("B")
    let filteredOne = await page.settles {
      page.view.listRows.flatMap { $0 }.filter {
        $0.identifier?.hasPrefix("settings.extensions.row.") == true
      }.count == 1
    }
    XCTAssertTrue(filteredOne)
    let editorAfterFirst = window.firstResponder as? NSTextView
    XCTAssertNotNil(
      editorAfterFirst,
      "Expected search field to keep focus after first letter, got \(String(describing: window.firstResponder))"
    )

    editorAfterFirst?.insertText(
      "e", replacementRange: editorAfterFirst?.selectedRange() ?? NSRange())
    page.view.settle()
    let staysInSearch = await page.settles { window.firstResponder is NSTextView }
    XCTAssertTrue(
      staysInSearch,
      "Expected search field to keep focus after second letter, got \(String(describing: window.firstResponder))"
    )
    XCTAssertEqual((window.firstResponder as? NSTextView)?.string, "Be")
  }

  func testOrderedListPlacesSharedBeforeProfileSpecific() {
    let items = [
      InstalledExtension(
        id: ExtensionEngine.id(0), name: "Local A", version: "1.0", isInAllProfiles: false,
        places: []),
      InstalledExtension(
        id: ExtensionEngine.id(1), name: "Shared B", version: "1.0", isInAllProfiles: true,
        places: []),
      InstalledExtension(
        id: ExtensionEngine.id(2), name: "Local C", version: "1.0", isInAllProfiles: false,
        places: []),
      InstalledExtension(
        id: ExtensionEngine.id(3), name: "Shared D", version: "1.0", isInAllProfiles: true,
        places: []),
    ]
    XCTAssertEqual(
      ExtensionListSelection.ordered(items, showsGroups: false).map(\.name),
      ["Local A", "Shared B", "Local C", "Shared D"])
    XCTAssertEqual(
      ExtensionListSelection.ordered(items, showsGroups: true).map(\.name),
      ["Shared B", "Shared D", "Local A", "Local C"])
  }

  func testSearchEmptyStateAndClearButtonRestoreList() async throws {
    let page = try await Page(profiles: 1, extensions: 2, shared: 0, size: Self.usual)
    defer { page.close() }

    page.view.type("NoSuchExtension")
    let empty = await page.settles {
      page.view.element("settings.extensions.remove") == nil
    }
    XCTAssertTrue(empty)

    let clear = try XCTUnwrap(page.view.button(Self.text("Clear search")))
    page.view.press(clear) { page.view.element("settings.extensions.remove") != nil }
    let restored = await page.settles { page.view.listRows.count == 2 }
    XCTAssertTrue(restored)
  }

  func testPinningAndOneProfileRemovalUpdateModelAndFocus() async throws {
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: Self.usual), styleMask: [.titled],
      backing: .buffered, defer: false)
    let page = try await Page(
      profiles: 2, extensions: 3, shared: 1, size: Self.usual, ownWindow: window)
    defer { page.close() }
    let model = try XCTUnwrap(page.state.installedExtensions)

    // Pin shared extension, then unshared extension, covering both isPinned/setPinned paths.
    let sharedPin = try XCTUnwrap(page.view.element("settings.extensions.showInToolbar"))
    XCTAssertFalse(sharedPin.isOn)
    page.view.press(sharedPin) {
      model.extensions.first.map(model.isPinned) == true
    }
    XCTAssertTrue(try XCTUnwrap(model.extensions.first).isInAllProfiles)

    page.view.selectListRow("settings.extensions.row.\(ExtensionEngine.id(1))")
    let selectedLocal = await page.settles {
      page.placeSwitch("Example 2", in: "Profile 1") != nil
    }
    XCTAssertTrue(selectedLocal)
    let localPin = try XCTUnwrap(page.view.element("settings.extensions.showInToolbar"))
    page.view.press(localPin) {
      model.extensions.first { $0.name == "Example 2" }.map(model.isPinned) == true
    }

    // In one-profile scope, removing from that profile removes it from the list and focuses list.
    page.state.selectProfile(page.engine.profileIDs[0])
    page.state.navigation.showExtensionsOfProfile()
    page.view.settle()
    let second = try XCTUnwrap(model.extensions.first { $0.name == "Example 2" })
    model.remove(second, from: page.engine.profileIDs[0])
    let movedToNext = await page.settles {
      page.placeSwitch("Example 3", in: "Profile 1") != nil
    }
    XCTAssertTrue(movedToNext)
    let focusedList = await page.settles { window.firstResponder is NSTableView }
    XCTAssertTrue(
      focusedList,
      "Expected list focus after removal, got \(String(describing: window.firstResponder))"
    )
  }

  func testSiteAccessRowIsOmittedWhenExtensionAsksForNoWebsites() async throws {
    let page = try await Page(
      profiles: 1, extensions: 1, shared: 0, size: Self.usual, hostPermissions: [])
    defer { page.close() }

    XCTAssertNotNil(page.view.element("settings.extensions.showInToolbar"))
    XCTAssertNil(page.view.element("settings.extensions.siteAccess"))
    XCTAssertNotNil(page.view.element("settings.extensions.remove"))
  }

  func testSearchFilterSelectsNextOrPreviousWhenCurrentIsFilteredOut() async throws {
    // Names stay in this exact alphabetical order so both assertions distinguish next/previous from
    // always falling back to the first matching item ("Alpha Keep").
    let names = ["Alpha Keep", "Beta Drop", "Charlie Keep", "Delta Drop"]
    let page = try await Page(
      profiles: 1, extensions: names.count, shared: 0, size: Self.usual, names: names)
    defer { page.close() }

    // Select Beta Drop (index 1), then filter to "Keep" -> Charlie Keep (next surviving) is chosen.
    page.view.selectListRow("settings.extensions.row.\(ExtensionEngine.id(1))")
    let selectedBeta = await page.settles {
      page.placeSwitch("Beta Drop", in: "Profile 1") != nil
    }
    XCTAssertTrue(selectedBeta)

    page.view.type("Keep")
    let selectedNext = await page.settles {
      page.placeSwitch("Charlie Keep", in: "Profile 1") != nil
    }
    XCTAssertTrue(selectedNext)

    // Clear search, select Delta Drop (last), then filter to "Keep" -> Charlie Keep (previous).
    page.view.type("")
    let restoredAll = await page.settles {
      page.view.listRows.count == names.count
    }
    XCTAssertTrue(restoredAll)
    page.view.selectListRow("settings.extensions.row.\(ExtensionEngine.id(3))")
    let selectedDelta = await page.settles {
      page.placeSwitch("Delta Drop", in: "Profile 1") != nil
    }
    XCTAssertTrue(selectedDelta)

    page.view.type("Keep")
    let selectedPrevious = await page.settles {
      page.placeSwitch("Charlie Keep", in: "Profile 1") != nil
    }
    XCTAssertTrue(selectedPrevious)
  }

  func testScopeRowDoesNotPushOrClipSplitLayoutInSmallestWindow() async throws {
    let size = SettingsWindowShell.minimumSize
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      for scope in [SettingsNavigationModel.ExtensionScope.allProfiles, .oneProfile] {
        let fixture = try await Page.makeFixture(
          profiles: 6, extensions: 30, shared: 12, isOffInSecond: true)
        defer { fixture.cleanUp() }
        fixture.state.navigation.show(.extensions)
        fixture.state.navigation.extensionScope = scope
        let view = UnseenPage(
          BrowserSettingsView(state: fixture.state).environment(\.layoutDirection, direction),
          size: size)
        defer { view.close() }
        let settled = await Page.wait(view) {
          view.element("settings.extensions.remove") != nil
            && view.element("settings.extensions.scope") != nil
        }
        XCTAssertTrue(settled, "\(direction) \(scope)")
        XCTAssertEqual(view.host.bounds.size, size, "\(direction) \(scope)")

        let bounds = view.host.bounds.insetBy(dx: -1, dy: -1)
        let scopeControl = try XCTUnwrap(
          view.element("settings.extensions.scope"), "\(direction) \(scope)")
        let list = try XCTUnwrap(view.element("settings.extensions.list"), "\(direction) \(scope)")
        let add = try XCTUnwrap(view.element("settings.extensions.add"), "\(direction) \(scope)")
        let remove = try XCTUnwrap(
          view.element("settings.extensions.remove"), "\(direction) \(scope)")

        for (label, element) in [
          ("scope", scopeControl), ("list", list), ("add", add), ("remove", remove),
        ] {
          XCTAssertTrue(
            bounds.contains(element.frame),
            "\(label) clipped at \(element.frame) in \(size), \(direction), \(scope)")
        }
        // Scope row stays in the header above the split list without overlapping it.
        XCTAssertGreaterThanOrEqual(
          scopeControl.frame.minY, list.frame.maxY - 1,
          "scope \(scopeControl.frame) overlaps list \(list.frame), \(direction), \(scope)")
        XCTAssertEqual(list.frame.width, SettingsExtensionsPane.listWidth, accuracy: 2)
        XCTAssertFalse(
          list.frame.intersects(remove.frame),
          "list \(list.frame) overlaps remove \(remove.frame), \(direction), \(scope)")
      }
    }
  }

  func testOneProfileCanBeChosenAndShowsItsSwitchInDetails() async throws {
    let page = try await Page(
      profiles: 3, extensions: 2, shared: 1, size: Self.usual, isOffInSecond: true)
    defer { page.close() }
    page.state.selectProfile(page.engine.profileIDs[1])
    page.state.navigation.showExtensionsOfProfile()
    page.view.settle()

    XCTAssertFalse(page.view.has(Self.text("In all profiles")))
    XCTAssertTrue(page.view.has(SettingsL10n.format("Only in %@", .string("Profile 2"))))
    let first = try XCTUnwrap(page.placeSwitch("Example 1", in: "Profile 2"))
    XCTAssertFalse(first.isOn)
    page.view.press(first) { page.engine.enabled("Example 1") == [true, true, true] }
    XCTAssertEqual(page.engine.enabled("Example 1"), [true, true, true])
    XCTAssertNil(page.placeSwitch("Example 1", in: "Profile 1"))
  }

  func testTheOnlyExtensionShowsItsDetailsAtOnce() async throws {
    let page = try await Page(profiles: 2, extensions: 1, shared: 0, size: Self.usual)
    defer { page.close() }

    XCTAssertNotNil(page.view.element("settings.extensions.remove"))
    XCTAssertNotNil(page.view.element("settings.extensions.useInAll"))
    XCTAssertEqual(
      page.view.element("settings.extensions.privateWindows")?.text,
      ExtensionDetails.privateWindowsStatusSummary())
  }

  func testTheSwitchForAllProfilesChangesEveryCopy() async throws {
    let page = try await Page(profiles: 3, extensions: 1, shared: 1, size: Self.usual)
    defer { page.close() }

    page.view.press(try XCTUnwrap(page.view.element("settings.extensions.allProfiles"))) {
      page.engine.enabled("Example 1") == [false, false, false]
    }
    XCTAssertEqual(page.engine.enabled("Example 1"), [false, false, false])
    let isOff = await page.settles {
      page.view.element("settings.extensions.allProfiles").map { !$0.isOn } ?? false
    }
    XCTAssertTrue(isOff)
    page.view.press(try XCTUnwrap(page.view.element("settings.extensions.allProfiles"))) {
      page.engine.enabled("Example 1") == [true, true, true]
    }
    XCTAssertEqual(page.engine.enabled("Example 1"), [true, true, true])
  }

  func testOneProfileShowsNoProfilePart() async throws {
    let page = try await Page(profiles: 1, extensions: 3, shared: 0, size: Self.usual)
    defer { page.close() }

    XCTAssertNil(page.view.element("settings.extensions.allProfiles"))
    XCTAssertFalse(page.view.has(Self.text("Only in some")))
    XCTAssertFalse(page.view.has("Profile 1"))
    XCTAssertNil(page.view.element("settings.extensions.scope"))
    XCTAssertNotNil(page.placeSwitch("Example 1", in: "Profile 1"))
    XCTAssertNil(page.view.element("settings.extensions.useInAll"))
  }

  func testNoExtensionSaysSo() async throws {
    let page = try await Page(profiles: 6, extensions: 0, shared: 0, size: Self.usual)
    defer { page.close() }

    XCTAssertTrue(page.view.has(Self.text("No Extensions")))
    XCTAssertNil(page.view.element("settings.extensions.remove"))
  }

  func testTheButtonWithThePlusSaysWhatItAdds() async throws {
    let page = try await Page(profiles: 2, extensions: 1, shared: 0, size: Self.usual)
    defer { page.close() }
    let addMenu = try XCTUnwrap(page.view.element("settings.extensions.add"))
    XCTAssertEqual(addMenu.role, .menuButton)
    XCTAssertTrue(
      page.view.menuNames.contains([Self.text("Add Extensions…")]), "\(page.view.menuNames)")
    let popUp = try XCTUnwrap(
      Self.popUpButton(in: page.view.host, identifier: "settings.extensions.add"),
      "Add Extensions menu must use AppKit pop-up button backing so macOS 27 keeps it in the AX tree"
    )
    let frameInHost = popUp.convert(popUp.bounds, to: page.view.host)
    XCTAssertGreaterThanOrEqual(frameInHost.width, 35)
    XCTAssertGreaterThanOrEqual(frameInHost.height, 21)
    let leftPoint = page.view.host.convert(
      NSPoint(x: frameInHost.minX + 3, y: frameInHost.midY), to: page.view.host.superview)
    let rightPoint = page.view.host.convert(
      NSPoint(x: frameInHost.maxX - 3, y: frameInHost.midY), to: page.view.host.superview)
    XCTAssertEqual(page.view.host.hitTest(leftPoint)?.isDescendant(of: popUp), true)
    XCTAssertEqual(page.view.host.hitTest(rightPoint)?.isDescendant(of: popUp), true)
    let menu = try XCTUnwrap(popUp.menu)
    menu.update()
    XCTAssertTrue(menu.items.contains { $0.title == "Profile 1" })
  }

  private static func popUpButton(in view: NSView, identifier: String) -> NSPopUpButton? {
    if let button = view as? NSPopUpButton,
      button.accessibilityIdentifier() == identifier
        || button.cell?.accessibilityIdentifier() == identifier
    {
      return button
    }
    return view.subviews.lazy.compactMap { popUpButton(in: $0, identifier: identifier) }.first
  }

  func testNothingReachesOverTheEdge() async throws {
    for (profiles, extensions, shared) in [(1, 1, 0), (1, 3, 0), (6, 30, 12), (10, 30, 12)] {
      for direction in [LayoutDirection.leftToRight, .rightToLeft] {
        let page = try await Page(
          profiles: profiles, extensions: extensions, shared: shared, size: Self.smallest,
          direction: direction)
        defer { page.close() }
        for name in ["settings.extensions.remove", "settings.extensions.add"] {
          let button = try XCTUnwrap(page.view.element(name), "\(name), \(profiles) profiles")
          XCTAssertTrue(
            page.view.host.bounds.insetBy(dx: -1, dy: -1).contains(button.frame),
            "\(name) at \(button.frame), \(profiles) profiles, \(direction)")
        }
        let edges = page.view.host.bounds
        for element in page.view.elements where !element.text.isEmpty {
          XCTAssertTrue(
            element.frame.minX >= edges.minX - 1 && element.frame.maxX <= edges.maxX + 1,
            "\(element.text) at \(element.frame), \(profiles) profiles, \(direction)")
        }
      }
    }
  }

  func testPicturesOfThePage() async throws {
    let folder = URL(
      fileURLWithPath:
        "build/Verification/extensions-page/\(BrowserLanguage.currentLaunchLanguage.localeIdentifier)",
      isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let isRightToLeft = BrowserLanguage.currentLaunchLanguage.isRightToLeft
    for (profiles, extensions, shared) in [
      (1, 1, 0), (1, 3, 0), (1, 30, 0), (6, 1, 1), (6, 3, 1), (6, 30, 12),
    ] {
      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let page = try await Page(
          profiles: profiles, extensions: extensions, shared: shared, size: Self.usual,
          direction: isRightToLeft ? .rightToLeft : .leftToRight, appearance: appearance,
          isOffInSecond: profiles > 1)
        defer { page.close() }
        let picture = try VisualCapture.bitmap(of: page.view.host)
        let name = "\(extensions)x\(profiles)-\(appearance == .aqua ? "light" : "dark").png"
        try XCTUnwrap(picture.representation(using: .png, properties: [:]))
          .write(to: folder.appending(path: name))
      }
    }
  }

  func testRealWindowPicturesOfThePage() async throws {
    let folder = URL(
      fileURLWithPath:
        "build/Verification/extensions-page/\(BrowserLanguage.currentLaunchLanguage.localeIdentifier)",
      isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let direction: LayoutDirection =
      BrowserLanguage.currentLaunchLanguage.isRightToLeft ? .rightToLeft : .leftToRight
    let scenarios:
      [(
        name: String, profiles: Int, extensions: Int, shared: Int, size: NSSize,
        alwaysScrollBars: Bool
      )] = [
        ("C-settings-30x6", 6, 30, 12, SettingsWindowShell.size, false),
        ("C-settings-3x1", 1, 3, 0, SettingsWindowShell.size, false),
        ("C-settings-30x6-smallest", 6, 30, 12, SettingsWindowShell.minimumSize, false),
        ("C-settings-30x6-scrollbars", 6, 30, 12, SettingsWindowShell.size, true),
      ]
    for scenario in scenarios {
      let previousScrollBars = UserDefaults.standard.object(forKey: "AppleShowScrollBars")
      if scenario.alwaysScrollBars {
        UserDefaults.standard.set("Always", forKey: "AppleShowScrollBars")
      }
      defer {
        if scenario.alwaysScrollBars {
          if let previousScrollBars {
            UserDefaults.standard.set(previousScrollBars, forKey: "AppleShowScrollBars")
          } else {
            UserDefaults.standard.removeObject(forKey: "AppleShowScrollBars")
          }
        }
      }
      for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let fixture = try await Page.makeFixture(
          profiles: scenario.profiles, extensions: scenario.extensions, shared: scenario.shared,
          isOffInSecond: scenario.profiles > 1)
        defer { fixture.cleanUp() }
        fixture.state.navigation.show(.extensions)
        let capture = TitledWindowCapture(
          BrowserSettingsView(state: fixture.state).environment(\.layoutDirection, direction),
          size: scenario.size, appearance: appearance)
        defer { capture.close() }
        _ = await eventually {
          capture.host.layoutSubtreeIfNeeded()
          return fixture.state.extensionManagers.allSatisfy { !$0.extensions.isEmpty }
        }
        _ = try capture.render(to: folder.appending(path: "\(scenario.name)-\(label).png"))
      }
    }
  }

  private static func text(_ key: String) -> String { SettingsL10n.string(key) }
}

@MainActor private final class Page {
  struct Fixture {
    let engine: ExtensionEngine
    let state: BrowserSettingsState
    let catalog: URL

    func cleanUp() { try? FileManager.default.removeItem(at: catalog) }
  }

  let engine: ExtensionEngine
  let state: BrowserSettingsState
  let view: UnseenPage
  private let catalog: URL

  static func makeFixture(
    profiles count: Int, extensions: Int, shared: Int, isOffInSecond: Bool = false,
    names customNames: [String]? = nil, hostPermissions: [String] = ["<all_urls>"]
  ) async throws -> Fixture {
    let engine = ExtensionEngine(
      profiles: count, extensions: extensions, isOffInSecond: isOffInSecond, names: customNames,
      hostPermissions: hostPermissions)
    let catalog = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    let intents = (0..<shared).map { ["id": ExtensionEngine.id($0), "approvedVersion": "1.0"] }
    try JSONSerialization.data(
      withJSONObject: ["schemaVersion": 2, "intents": intents, "pinned": [String]()]
    ).write(to: catalog)
    let adapter = ShaarExtensionsAdapter(shaar: ExtensionListTransport(lists: engine.lists))
    let names = Dictionary(
      uniqueKeysWithValues: engine.profileIDs.enumerated().map { ($1, "Profile \($0 + 1)") })
    let model = SharedExtensionSettingsModel(
      home: try ShaarExtensionHome(fileURL: catalog, adapter: adapter), adapter: adapter,
      profiles: { names })
    await model.reload()
    let state = BrowserSettingsState(
      workspace: try SettingsFixture.workspace(
        profiles: engine.profileIDs.map { BrowserProfile(id: $0, name: names[$0] ?? "") }),
      preferences: BrowserPreferencesStore(), runtime: engine, sharedExtensions: model)
    return Fixture(engine: engine, state: state, catalog: catalog)
  }

  static func wait(_ view: UnseenPage, _ condition: () -> Bool) async -> Bool {
    await eventually {
      if condition() { return true }
      view.settle()
      return condition()
    }
  }

  init(
    profiles count: Int, extensions: Int, shared: Int, size: NSSize,
    direction: LayoutDirection = .leftToRight, appearance: NSAppearance.Name = .aqua,
    isOffInSecond: Bool = false, names customNames: [String]? = nil,
    hostPermissions: [String] = ["<all_urls>"], ownWindow: NSWindow? = nil
  ) async throws {
    let fixture = try await Self.makeFixture(
      profiles: count, extensions: extensions, shared: shared, isOffInSecond: isOffInSecond,
      names: customNames, hostPermissions: hostPermissions)
    engine = fixture.engine
    state = fixture.state
    catalog = fixture.catalog
    view = UnseenPage(
      SettingsExtensionsPane(state: state)
        .environment(\.layoutDirection, direction)
        .background(Color(nsColor: .windowBackgroundColor)),
      size: size, appearance: appearance, in: ownWindow)
    _ = await settles {
      extensions == 0
        ? view.has(SettingsL10n.string("No Extensions"))
        : view.element("settings.extensions.remove") != nil
          && state.extensionManagers.allSatisfy { !$0.extensions.isEmpty }
    }
  }

  func close() {
    view.close()
    try? FileManager.default.removeItem(at: catalog)
  }

  func placeSwitch(_ name: String, in profile: String) -> UnseenPage.Element? {
    let label = InstalledExtensionAccessibility.switchLabel(
      extensionName: name, profileName: profile)
    return view.elements.first { $0.text == label }
  }

  /// The answers of the engine arrive between the steps of a test, not while it waits in one.
  func settles(_ condition: () -> Bool) async -> Bool {
    await Self.wait(view, condition)
  }
}

/// Holds the extensions of every profile, as the engine does.
private final class ExtensionEngine: ARCChromiumRuntime {
  let profileIDs: [UUID]
  private let count: Int
  private let customNames: [String]?
  private let hostPermissions: [String]
  private var off: Set<String> = []
  private var removed: Set<String> = []

  init(
    profiles: Int, extensions: Int, isOffInSecond: Bool, names: [String]? = nil,
    hostPermissions: [String] = ["<all_urls>"]
  ) {
    profileIDs = (0..<profiles).map { _ in UUID() }
    count = extensions
    customNames = names
    self.hostPermissions = hostPermissions
    if isOffInSecond { off = [profileIDs[1].uuidString + Self.id(0)] }
    super.init()
  }

  static func id(_ index: Int) -> String {
    let letters = Array("abcdefghijklmnop")
    return String(repeating: "a", count: 30) + [letters[index / 16], letters[index % 16]]
  }

  var lists: [UUID: Data] {
    Dictionary(
      uniqueKeysWithValues: profileIDs.map { profile in
        let reply: [String: Any] = [
          "schemaVersion": 1, "extensions": list(profile.uuidString),
        ]
        return (profile, (try? JSONSerialization.data(withJSONObject: reply)) ?? Data())
      })
  }

  /// Whether the extension is on, for each profile.
  func enabled(_ name: String) -> [Bool] {
    profileIDs.map { profile in
      list(profile.uuidString).first { $0["name"] as? String == name }?["enabled"] as? Bool
        ?? false
    }
  }

  func has(_ name: String) -> Bool {
    profileIDs.contains { profile in
      list(profile.uuidString).contains { $0["name"] as? String == name }
    }
  }

  private func list(_ profileID: String) -> [[String: Any]] {
    (0..<count).compactMap { index in
      let id = Self.id(index)
      guard !removed.contains(profileID + id) else { return nil }
      let name = customNames?[index] ?? "Example \(index + 1)"
      return [
        "id": id, "name": name, "version": "1.0", "description": "",
        "enabled": !off.contains(profileID + id), "mayDisable": true, "incognitoEnabled": false,
        "source": 4, "fromWebStore": true, "permissions": ["storage"],
        "hostPermissions": hostPermissions,
      ]
    }
  }

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }
  override func extensionsDirectory(forProfileID profileID: String) -> URL? { nil }
  override func downloadsDirectory(forProfileID profileID: String) -> URL? { nil }
  override func manageExtensions(
    forProfileID profileID: String, operation: ARCExtensionManagementOperation,
    extensionID: String?, enabled: Bool, completion: @escaping (String?) -> Void
  ) {
    if operation == .setEnabled, let extensionID {
      if enabled {
        off.remove(profileID + extensionID)
      } else {
        off.insert(profileID + extensionID)
      }
    } else if operation == .uninstall, let extensionID {
      removed.insert(profileID + extensionID)
    }
    let data = try? JSONSerialization.data(withJSONObject: list(profileID))
    completion(data.map { String(decoding: $0, as: UTF8.self) })
  }
}

private struct ExtensionListTransport: ShaarExtensionsTransport {
  let lists: [UUID: Data]

  func submitExtensions(
    profileID: UUID, operation: ShaarExtensionsOperation, arguments: Data
  ) async throws -> Data {
    guard operation == .list, let list = lists[profileID] else {
      return Data(#"{"schemaVersion":1,"updated":true}"#.utf8)
    }
    return list
  }
}

@MainActor
extension BrowserSettingsState {
  fileprivate var extensionManagers: [ExtensionManagerModel] {
    profiles.compactMap { extensionManager(for: $0.id) }
  }
}
