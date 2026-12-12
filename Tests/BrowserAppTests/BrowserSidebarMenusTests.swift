// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import SwiftUI
import Testing

@testable import ArcusisBrowser

@MainActor
private final class MenuTestPasteboard: PasteAndGoPasteboard {
  var value: String?

  func string(forType type: NSPasteboard.PasteboardType) -> String? { value }
}

@Suite @MainActor struct BrowserSidebarMenusTests {
  private func collectMenuControls(in view: NSView) -> [NSControl] {
    var controls: [NSControl] = []
    if let control = view as? NSControl {
      controls.append(control)
    }
    for subview in view.subviews {
      controls.append(contentsOf: collectMenuControls(in: subview))
    }
    return controls
  }

  @Test func spaceHeaderLeftClickMenuRendersAndExposesSpaceActions() throws {
    let store = BrowserStore(sessionFile: nil)
    #expect(BrowserSidebar.showsSpaceHeaderMenu(for: store))
    let host = NSHostingView(rootView: BrowserSidebar(store: store))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 600),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()

    // SwiftUI Menu in the Space header renders an interactive menu control alongside the footer Menu.
    let controls = collectMenuControls(in: host)
    #expect(controls.count >= 1)

    let expectedCanDelete = store.session.spaces.count > 1
    #expect(
      SpaceMenuContent.canDeleteSpace(spaceCount: store.session.spaces.count) == expectedCanDelete)
    #expect(SpaceMenuContent.canDeleteSpace(spaceCount: 1) == false)

    // Verify SpaceMenuContent renders cleanly for the selected Space.
    let menuHost = NSHostingView(
      rootView: Menu("Space") {
        SpaceMenuContent(store: store, space: store.session.selectedSpace)
      })
    menuHost.layoutSubtreeIfNeeded()
    #expect(menuHost.fittingSize.width > 0)
  }

  @Test func privateWindowSpaceHeaderDoesNotExposeSpaceMenu() throws {
    let privateStore = BrowserStore(privateSession: .fresh())
    #expect(!BrowserSidebar.showsSpaceHeaderMenu(for: privateStore))
    let host = NSHostingView(rootView: BrowserSidebar(store: privateStore))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 600),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()

    let normalStore = BrowserStore(sessionFile: nil)
    #expect(BrowserSidebar.showsSpaceHeaderMenu(for: normalStore))
    let normalHost = NSHostingView(rootView: BrowserSidebar(store: normalStore))
    let normalWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 600),
      styleMask: .borderless, backing: .buffered, defer: false)
    normalWindow.isReleasedWhenClosed = false
    normalWindow.contentView = normalHost
    defer {
      normalWindow.contentView = nil
      normalWindow.close()
    }
    normalHost.layoutSubtreeIfNeeded()

    // Private window omits the Space header Menu control present in normal windows.
    #expect(collectMenuControls(in: host).count < collectMenuControls(in: normalHost).count)
  }

  @Test func tabContextMenuDuplicateCopyURLReloadAndCloseOtherTabs() throws {
    let store = BrowserStore(sessionFile: nil)
    let spaceID = store.session.selectedSpaceID
    let trackedURL = URL(
      string: "https://example.com/article?utm_source=newsletter&id=42&fbclid=abc")!
    let secondURL = URL(string: "https://example.org/docs")!
    let pinnedURL = URL(string: "https://pinned.example.com/")!

    guard let firstTabID = store.session.open(trackedURL) else {
      Issue.record("Failed to open first tab")
      return
    }
    #expect(!store.canCloseOtherTabs(keeping: firstTabID, in: spaceID))

    // Reload action
    #expect(!store.canReloadPage(firstTabID))
    var reloadedTabs: [UUID] = []
    store.onReloadPage = { id, _, _ in
      reloadedTabs.append(id)
      return true
    }
    #expect(store.canReloadPage(firstTabID))
    #expect(store.reloadTab(firstTabID))
    #expect(reloadedTabs == [firstTabID])

    // Copy URL strips trackers and shows toast
    let pasteboard = NSPasteboard.withUniqueName()
    #expect(store.copyTabURL(firstTabID, in: spaceID, to: pasteboard))
    #expect(pasteboard.string(forType: .string) == "https://example.com/article?id=42")
    #expect(store.toast == ShellL10n.string("Copied URL"))

    // Duplicate Tab opens a second tab with the same URL in the current space
    let duplicatedID = store.duplicateTab(firstTabID, in: spaceID)
    #expect(duplicatedID != nil)
    #expect(duplicatedID != firstTabID)
    #expect(store.session.selectedSpace.tabs.count == 2)
    #expect(store.session.selectedSpace.tabs.last?.url == trackedURL)
    #expect(store.session.selectedSpace.selectedTabID == duplicatedID)

    // Add another unpinned tab and a pinned tab
    guard let secondTabID = store.session.open(secondURL),
      let pinnedTabID = store.session.open(pinnedURL)
    else {
      Issue.record("Failed to open additional tabs")
      return
    }
    store.togglePin(pinnedTabID)
    #expect(store.canCloseOtherTabs(keeping: firstTabID, in: spaceID))

    // Close Other Tabs closes other unpinned tabs, preserving kept tab and pinned tabs
    let closedCount = store.closeOtherTabs(keeping: firstTabID, in: spaceID)
    #expect(closedCount == 2)
    let remainingIDs = Set(store.session.selectedSpace.tabs.map(\.id))
    #expect(remainingIDs == Set([firstTabID, pinnedTabID]))
    #expect(!remainingIDs.contains(secondTabID))
    #expect(!store.canCloseOtherTabs(keeping: firstTabID, in: spaceID))
  }

  @Test func duplicateTabOnAboutBlankDoesNotMutateSelectedSpace() throws {
    let base = BrowserSession.fresh()
    let profile = BrowserProfile(name: "Main")
    let blankTab = BrowserTab(url: URL(string: "about:blank")!)
    let otherSpace = BrowserSpace(
      profileID: profile.id, name: "Other", symbol: base.selectedSpace.symbol,
      tint: base.selectedSpace.tint, tabs: [blankTab])
    let activeSpace = BrowserSpace(
      profileID: profile.id, name: "Active", symbol: base.selectedSpace.symbol,
      tint: base.selectedSpace.tint)
    let session = try BrowserSession(
      profiles: [profile], spaces: [activeSpace, otherSpace], selectedSpaceID: activeSpace.id)
    let store = BrowserStore(session: session)

    let duplicatedID = store.duplicateTab(blankTab.id, in: otherSpace.id)
    #expect(duplicatedID == nil)
    #expect(store.session.selectedSpaceID == activeSpace.id)
    let otherTabCount = store.session.spaces.first { $0.id == otherSpace.id }?.tabs.count
    #expect(otherTabCount == 1)
  }

  @Test func closeOtherTabsIgnoresUnknownTabID() throws {
    let store = BrowserStore(sessionFile: nil)
    let spaceID = store.session.selectedSpaceID
    let openedFirst = store.session.open(URL(string: "https://example.com/1")!)
    let openedSecond = store.session.open(URL(string: "https://example.com/2")!)
    let firstID = try #require(openedFirst)
    let secondID = try #require(openedSecond)
    let unknownID = UUID()

    #expect(!store.canCloseOtherTabs(keeping: unknownID, in: spaceID))
    #expect(store.closeOtherTabs(keeping: unknownID, in: spaceID) == 0)
    #expect(Set(store.session.selectedSpace.tabs.map(\.id)) == Set([firstID, secondID]))
  }

  @Test func copyURLRejectsAboutBlank() throws {
    let store = BrowserStore(sessionFile: nil)
    let pasteboard = NSPasteboard.withUniqueName()
    pasteboard.clearContents()
    pasteboard.setString("existing", forType: .string)

    let blankURL = URL(string: "about:blank")!
    #expect(!BrowserStore.canCopyURL(nil))
    #expect(!BrowserStore.canCopyURL(blankURL))
    #expect(!store.copyURL(blankURL, to: pasteboard))
    #expect(pasteboard.string(forType: .string) == "existing")
    #expect(store.toast == nil)
  }

  @Test func pageAddressFieldContextMenuCopyURLAndPasteAndGo() throws {
    let store = BrowserStore(sessionFile: nil)
    let pasteboard = MenuTestPasteboard()

    #expect(!PageAddressField.canPasteAndGo(in: store, pasteboard: pasteboard))

    pasteboard.value = "https://shaar.example/welcome"
    #expect(PageAddressField.canPasteAndGo(in: store, pasteboard: pasteboard))

    var navigatedURL: URL?
    let opened = PageAddressField.pasteAndGo(in: store, pasteboard: pasteboard) { url in
      navigatedURL = url
      return true
    }
    #expect(opened)
    // With no selected page, PasteAndGoCommand opens a new tab in the store.
    #expect(navigatedURL == nil)
    #expect(store.session.selectedPage?.tab.url == URL(string: "https://shaar.example/welcome"))

    // With a selected page, PasteAndGoCommand routes through navigate.
    pasteboard.value = "https://shaar.example/next"
    let navigated = PageAddressField.pasteAndGo(in: store, pasteboard: pasteboard) { url in
      navigatedURL = url
      return true
    }
    #expect(navigated)
    #expect(navigatedURL == URL(string: "https://shaar.example/next"))
  }

  @Test func pasteAndGoValidatesClipboardAndSplitTargetBeforeChangingFocus() throws {
    let store = BrowserStore(sessionFile: nil)
    let openedFirst = store.session.open(URL(string: "https://example.com/1")!)
    let openedSecond = store.session.open(URL(string: "https://example.com/2")!)
    let first = try #require(openedFirst)
    let second = try #require(openedSecond)
    store.splitTabs(first, second)
    store.focusSplitTab(first)
    let pasteboard = MenuTestPasteboard()
    var navigatedTabs: [UUID] = []
    @MainActor func paste() -> Bool {
      PageAddressField.pasteAndGo(in: store, tabID: second, pasteboard: pasteboard) { _ in
        guard let tab = store.session.selectedPage?.tab.id else { return false }
        navigatedTabs.append(tab)
        return true
      }
    }

    pasteboard.value = "javascript:alert(1)"
    #expect(!paste())
    #expect(store.session.selectedPage?.tab.id == first)
    pasteboard.value = "https://example.com/destination"
    #expect(PageAddressField.canPasteAndGo(in: store, tabID: second, pasteboard: pasteboard))
    #expect(paste())
    #expect(navigatedTabs == [second])

    store.focusSplitTab(first)
    store.closeTab(second)
    #expect(!PageAddressField.canPasteAndGo(in: store, tabID: second, pasteboard: pasteboard))
    #expect(!paste())
    #expect(navigatedTabs == [second])
    #expect(store.session.selectedPage?.tab.id == first)
  }

  @Test func chromiumPageContainerViewContextMenuConstructionAndActions() throws {
    let container = ChromiumPageContainerView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    #expect(container.makeContextMenu() == nil)

    let store = BrowserStore(sessionFile: nil)
    let pasteboard = NSPasteboard.withUniqueName()
    let trackedURL = URL(string: "https://example.com/page?utm_medium=email&ref=1&gclid=xyz")!

    var backCount = 0
    var forwardCount = 0
    var reloadCount = 0
    var inspectCount = 0
    var printCount = 0

    container.contextMenuActions = ChromiumPageContextMenuActions(
      canGoBack: { true },
      goBack: { backCount += 1 },
      canGoForward: { false },
      goForward: { forwardCount += 1 },
      canReload: { true },
      reload: { reloadCount += 1 },
      currentURL: { trackedURL },
      copyURL: { url in _ = store.copyURL(url, to: pasteboard) },
      canInspect: { true },
      inspect: { inspectCount += 1 },
      canPrint: { true },
      printPage: { printCount += 1 }
    )

    let menu = try #require(container.makeContextMenu())
    let titles = menu.items.map { $0.isSeparatorItem ? "---" : $0.title }
    #expect(
      titles == [
        ShellL10n.string("Back"),
        ShellL10n.string("Forward"),
        ShellL10n.string("Reload"),
        "---",
        ShellL10n.string("Copy URL"),
        ShellL10n.string("Copy"),
        ShellL10n.string("Paste"),
        ShellL10n.string("Select All"),
        "---",
        ShellL10n.string("Inspect"),
        ShellL10n.string("Print…"),
      ])

    @MainActor func item(titled key: String) throws -> NSMenuItem {
      try #require(menu.items.first { $0.title == ShellL10n.string(key) })
    }

    let backItem = try item(titled: "Back")
    let forwardItem = try item(titled: "Forward")
    let reloadItem = try item(titled: "Reload")
    let copyURLItem = try item(titled: "Copy URL")
    let copyItem = try item(titled: "Copy")
    let pasteItem = try item(titled: "Paste")
    let selectAllItem = try item(titled: "Select All")
    let inspectItem = try item(titled: "Inspect")
    let printItem = try item(titled: "Print…")

    #expect(backItem.isEnabled)
    #expect(!forwardItem.isEnabled)
    #expect(reloadItem.isEnabled)
    #expect(copyURLItem.isEnabled)
    #expect(copyItem.target == nil && copyItem.action == #selector(NSText.copy(_:)))
    #expect(pasteItem.target == nil && pasteItem.action == #selector(NSText.paste(_:)))
    #expect(
      selectAllItem.target == nil && selectAllItem.action == #selector(NSResponder.selectAll(_:)))
    #expect(!copyItem.isEnabled)
    #expect(!pasteItem.isEnabled)
    #expect(!selectAllItem.isEnabled)
    #expect(inspectItem.isEnabled)
    #expect(printItem.isEnabled)

    // Trigger each custom action and verify it executes
    _ = (backItem.target as? NSObject)?.perform(backItem.action, with: backItem)
    _ = (reloadItem.target as? NSObject)?.perform(reloadItem.action, with: reloadItem)
    _ = (copyURLItem.target as? NSObject)?.perform(copyURLItem.action, with: copyURLItem)
    _ = (inspectItem.target as? NSObject)?.perform(inspectItem.action, with: inspectItem)
    _ = (printItem.target as? NSObject)?.perform(printItem.action, with: printItem)

    #expect(backCount == 1)
    #expect(forwardCount == 0)
    #expect(reloadCount == 1)
    #expect(pasteboard.string(forType: .string) == "https://example.com/page?ref=1")
    #expect(store.toast == ShellL10n.string("Copied URL"))
    #expect(inspectCount == 1)
    #expect(printCount == 1)
  }

  @Test func newTabAndContextMenuStringsHaveHebrewTranslations() {
    #expect(
      BrowserLocalization.string("Duplicate Tab", table: "Shell", language: .english)
        == "Duplicate Tab")
    #expect(
      BrowserLocalization.string("Duplicate Tab", table: "Shell", language: .hebrew)
        == "שכפול לשונית")
    #expect(
      BrowserLocalization.string("Close Other Tabs", table: "Shell", language: .english)
        == "Close Other Tabs")
    #expect(
      BrowserLocalization.string("Close Other Tabs", table: "Shell", language: .hebrew)
        == "סגירת לשוניות אחרות")
    #expect(
      BrowserLocalization.string("Inspect", table: "Shell", language: .english) == "Inspect")
    #expect(
      BrowserLocalization.string("Inspect", table: "Shell", language: .hebrew) == "בדיקה")
  }

  @Test func copyURLMenuRejectsAboutSchemesAndOpenCommandPanel() throws {
    let store = BrowserStore(sessionFile: nil)
    store.perform(.open(URL(string: "https://example.com/?utm_source=x")!))
    #expect(NativeBrowserHost.copyURLMenuAvailable(in: store, menusEnabled: true))

    store.showAddressEditor()
    #expect(!NativeBrowserHost.copyURLMenuAvailable(in: store, menusEnabled: true))
    store.dismissCommand()
    #expect(NativeBrowserHost.copyURLMenuAvailable(in: store, menusEnabled: true))

    let base = BrowserSession.fresh()
    let profile = BrowserProfile(name: "Main")
    let blankTab = BrowserTab(url: URL(string: "about:blank")!)
    let space = BrowserSpace(
      profileID: profile.id, name: "Main", symbol: base.selectedSpace.symbol,
      tint: base.selectedSpace.tint, tabs: [blankTab], selectedTabID: blankTab.id)
    let blankSession = try BrowserSession(
      profiles: [profile], spaces: [space], selectedSpaceID: space.id)
    let blankStore = BrowserStore(session: blankSession)
    #expect(!NativeBrowserHost.copyURLMenuAvailable(in: blankStore, menusEnabled: true))
    #expect(!BrowserStore.canCopyURL(URL(string: "about:srcdoc")))
  }

  @Test func privateWindowDisablesSpaceManagementCommands() {
    #expect(!PrivateBrowserHost.supportsPrivateCommand(.newSpace))
    #expect(!PrivateBrowserHost.supportsPrivateCommand(.editSpace))
  }

  @Test func tabContextMenuReloadRespectsCommandPaletteAndMaterialization() throws {
    let store = BrowserStore(sessionFile: nil)
    let openedFirst = store.session.open(URL(string: "https://example.com/1")!)
    let openedSecond = store.session.open(URL(string: "https://example.com/2")!)
    let firstID = try #require(openedFirst)
    let secondID = try #require(openedSecond)

    var reloaded: [UUID] = []
    store.onReloadPage = { id, _, _ in
      reloaded.append(id)
      return true
    }

    // Selected and unselected tabs can reload when command launcher is closed.
    #expect(store.canReloadTab(firstID))
    #expect(store.canReloadTab(secondID))

    // Opening the command palette disables tab reload so context menu cannot silently fail.
    store.showAddressEditor()
    #expect(store.commandIsOpen)
    #expect(!store.canReloadTab(firstID))
    #expect(!store.canReloadTab(secondID))
    #expect(!store.reloadTab(secondID))
    #expect(!store.reloadTab(firstID))
    #expect(reloaded.isEmpty)
    // currentPageAllowsReload still ignores commandIsOpen for afterLauncher command routing.
    #expect(store.currentPageAllowsReload)

    store.dismissCommand()
    #expect(store.canReloadTab(secondID))
    #expect(store.reloadTab(secondID))
    #expect(reloaded == [secondID])

    // With a lazy engine attached, an unmaterialized unselected tab cannot be reloaded,
    // while a materialized tab or selected tab can.
    let engine = try BrowserEngine(
      events: BrowserRuntimeEvents(runtime: ARCChromiumRuntime()), store: store,
      presentsNativePanels: false, lazyPinnedTabs: true)
    defer { engine.suspensionTask?.cancel() }
    #expect(!engine.liveTabs.contains(firstID))
    #expect(!store.canReloadTab(firstID))
    #expect(!store.reloadTab(firstID))
    #expect(store.canReloadTab(secondID))

    engine.liveTabs.insert(firstID)
    #expect(store.canReloadTab(firstID))
  }

  @Test func spaceEditorRequestsIconPopoverOnlyOnFirstAnchorAppearance() {
    let controller = SpaceIconPopoverAnchor.Controller()
    var presentations = 0
    controller.onFirstAppearance = { presentations += 1 }
    _ = controller.view
    #expect(presentations == 0)
    controller.viewDidAppear()
    #expect(presentations == 1)
    controller.viewDidDisappear()
    controller.viewDidAppear()
    #expect(presentations == 1)
  }

  @Test func spaceEditorChecksCurrentFocusAndPresentationBeforeOpeningPicker() {
    #expect(
      SpaceEditor.shouldPresentIconPopover(focus: .icon, isPresented: false, isFinished: false))
    #expect(
      !SpaceEditor.shouldPresentIconPopover(focus: .name, isPresented: false, isFinished: false))
    #expect(
      !SpaceEditor.shouldPresentIconPopover(focus: .theme, isPresented: false, isFinished: false))
    #expect(
      !SpaceEditor.shouldPresentIconPopover(focus: .icon, isPresented: true, isFinished: false))
    #expect(
      !SpaceEditor.shouldPresentIconPopover(focus: .icon, isPresented: false, isFinished: true))
  }
}
