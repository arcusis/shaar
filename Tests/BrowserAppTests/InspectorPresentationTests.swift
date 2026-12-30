// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import Testing

@testable import ArcusisBrowser

@MainActor
private final class ManualToastScheduler: InspectorToastScheduling {
  @MainActor
  final class Timeout: InspectorToastCancellation {
    private let clear: @MainActor () -> Void
    private(set) var cancelled = false

    init(clear: @escaping @MainActor () -> Void) { self.clear = clear }

    func cancel() { cancelled = true }

    // Model a callback already queued when cancellation arrives.
    func fire() { clear() }
  }

  private(set) var timeouts: [Timeout] = []

  func schedule(_ clear: @escaping @MainActor () -> Void) -> any InspectorToastCancellation {
    let timeout = Timeout(clear: clear)
    timeouts.append(timeout)
    return timeout
  }
}

@Suite @MainActor struct InspectorPresentationTests {
  @Test func startsWithExpectedSectionAndMenuState() {
    let presentation = InspectorPresentation()

    #expect(presentation.collapsedSections == InspectorPresentation.defaultCollapsedSections)
    #expect(presentation.collapsedSections.contains("Design:Flex and grid"))
    #expect(presentation.collapsedSections.contains("Design:Visual overlays"))
    #expect(presentation.collapsedSections.contains("Code:Force state"))
    #expect(presentation.collapsedSections.contains("Code:Element overrides"))
    #expect(presentation.collapsedSections.contains("Code:Computed values"))
    #expect(presentation.collapsedSections.contains("Component:State"))
    #expect(presentation.collapsedSections.contains("Component:Hook state slots"))
    #expect(presentation.collapsedSections.contains("A11y:ARIA attributes"))
    #expect(presentation.collapsedSections.contains("A11y:Checks"))
    #expect(presentation.collapsedSections.contains("A11y:Accessibility audit"))
    #expect(presentation.collapsedSections.contains("Assets:SVG"))
    #expect(presentation.collapsedSections.contains("Assets:Fonts"))
    #expect(!presentation.collapsedSections.contains("Design:Layout"))
    #expect(!presentation.collapsedSections.contains("Design:Typography"))
    #expect(!presentation.collapsedSections.contains("Design:Colors"))
    #expect(!presentation.collapsedSections.contains("Code:Matched rules"))
    #expect(!presentation.collapsedSections.contains("Code:Styles"))
    #expect(!presentation.showCodeView)
    #expect(presentation.searchQuery.isEmpty)
    #expect(!presentation.isSearching)
    #expect(!presentation.isSearchFocused)
    #expect(presentation.searchFocusNonce == 0)
    #expect(!presentation.copyMenuOpen)
    #expect(presentation.toast == nil)
  }

  @Test func findShortcutRoutesToInspectorOnlyWhenFocusedInsideInspector() {
    let model = InspectorModel(
      target: .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com")!),
      engine: nil)
    model.open()
    defer { model.close() }

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
      styleMask: [.titled],
      backing: .buffered,
      defer: false)
    let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
    window.contentView = root

    let addressField = NSTextField(frame: NSRect(x: 20, y: 550, width: 500, height: 26))
    let pageView = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 540))
    let inspectorHost = NSView(frame: NSRect(x: 580, y: 0, width: 320, height: 540))
    let inspectorField = NSTextField(frame: NSRect(x: 592, y: 480, width: 200, height: 26))
    let inspectorChild = NSView(frame: NSRect(x: 12, y: 12, width: 100, height: 24))
    inspectorHost.addSubview(inspectorChild)
    root.addSubview(addressField)
    root.addSubview(pageView)
    root.addSubview(inspectorHost)
    root.addSubview(inspectorField)
    model.presentation.hostView = inspectorHost

    // Focus in page -> Cmd+F stays with page Find.
    #expect(
      !InspectorFindRouting.isResponderInsideInspector(pageView, inspectorView: inspectorHost))
    window.makeFirstResponder(pageView)
    #expect(!InspectorFindRouting.routeFind(inspector: model, window: window))
    #expect(model.presentation.searchFocusNonce == 0)

    // Focus in address field -> Cmd+F stays with page Find.
    window.makeFirstResponder(addressField)
    #expect(!InspectorFindRouting.routeFind(inspector: model, window: window))
    #expect(model.presentation.searchFocusNonce == 0)

    // Focus in shared root container -> Cmd+F stays with page Find.
    #expect(!InspectorFindRouting.isResponderInsideInspector(root, inspectorView: inspectorHost))

    // Focus on child view inside Inspector -> Cmd+F focuses Inspector search.
    window.makeFirstResponder(inspectorChild)
    #expect(InspectorFindRouting.routeFind(inspector: model, window: window))
    #expect(model.presentation.searchFocusNonce == 1)

    // Focus on sibling field physically inside Inspector bounds -> Cmd+F focuses Inspector search.
    window.makeFirstResponder(inspectorField)
    #expect(InspectorFindRouting.routeFind(inspector: model, window: window))
    #expect(model.presentation.searchFocusNonce == 2)

    // Explicit search focus -> Cmd+F stays in Inspector search.
    window.makeFirstResponder(pageView)
    model.presentation.isSearchFocused = true
    #expect(InspectorFindRouting.routeFind(inspector: model, window: window))
    #expect(model.presentation.searchFocusNonce == 3)

    // Non-element panel mode (no search field) -> falls back to page Find.
    model.setPanelMode(.api)
    #expect(!InspectorFindRouting.routeFind(inspector: model, window: window))
    #expect(model.presentation.searchFocusNonce == 3)
  }

  @Test func clickingFoldedSectionWhileSearchingOpensItAndIndexingIsLazy() {
    let presentation = InspectorPresentation()
    var evaluated = 0
    let collapsedIdle = presentation.isSectionCollapsed(
      "Design:Flex and grid",
      searchMatches: {
        evaluated += 1
        return true
      }())
    #expect(collapsedIdle)
    #expect(evaluated == 0)

    presentation.searchQuery = "unmatched-query"
    let foldedBySearch = presentation.isSectionCollapsed("Design:Layout", searchMatches: false)
    #expect(foldedBySearch)

    presentation.toggleSection("Design:Layout", currentlyCollapsed: foldedBySearch)
    #expect(!presentation.isSectionCollapsed("Design:Layout", searchMatches: false))

    presentation.toggleSection("Design:Layout", currentlyCollapsed: false)
    #expect(presentation.isSectionCollapsed("Design:Layout", searchMatches: false))

    // Changing search query resets manual search-time overrides.
    presentation.searchQuery = "other"
    #expect(presentation.searchExpandedOverrides.isEmpty)
  }

  @Test func searchFieldDisablesDOMArrowNavigationAndEscapeClearsBeforeClosing() {
    #expect(
      InspectorPanel.allowsDOMNavigation(
        panelMode: .element, tab: .design, copyMenuOpen: false, searchFocused: false))
    #expect(
      !InspectorPanel.allowsDOMNavigation(
        panelMode: .element, tab: .design, copyMenuOpen: false, searchFocused: true))
    #expect(
      !InspectorPanel.allowsDOMNavigation(
        panelMode: .element, tab: .notes, copyMenuOpen: false, searchFocused: false))

    let model = InspectorModel(
      target: .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com")!),
      engine: nil)
    model.open()
    defer { model.close() }
    model.presentation.searchQuery = "flex"

    #expect(InspectorPanel.handleEscape(for: model) == .clearedSearch)
    #expect(model.presentation.searchQuery.isEmpty)
    #expect(model.isOpen)

    #expect(InspectorPanel.handleEscape(for: model) == .closedInspector)
    #expect(!model.isOpen)
  }

  @Test func connectedAgentIndicatorState() {
    #expect(
      InspectorPanel.agentIndicatorState(connected: false, revocationUnconfirmed: false) == .hidden)
    #expect(
      InspectorPanel.agentIndicatorState(connected: true, revocationUnconfirmed: false)
        == .connected)
    #expect(
      InspectorPanel.agentIndicatorState(connected: false, revocationUnconfirmed: true) == .warning)
    #expect(
      InspectorPanel.agentIndicatorState(connected: true, revocationUnconfirmed: true) == .warning)
  }

  @Test func searchPreloadsMissingDetailsOncePerSelectionAndIsTabIndependent() async throws {
    let model = InspectorModel(
      target: .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com")!),
      engine: nil)
    model.open()
    defer { model.close() }
    let selection = InspectorPanelTests.fixtureSelection()
    try model.receive(selection)
    model.tab = .styles

    var preloadCount = 0
    model.presentation.searchQuery = "f"
    await model.prepareSearchIfNeeded {
      preloadCount += 1
      let a11y = InspectorAccessibilityData(
        aria: [], tabOrder: 1, tabLimit: false, warnings: [], role: "button",
        name: "Save changes", nameSource: "contents", ignored: false,
        properties: [.init(name: "focusable", value: "true")])
      try? model.details.receive(
        .accessibility(a11y), selectionID: selection.id, generation: model.documentGeneration,
        requireActiveTab: false)
    }
    #expect(preloadCount == 1)

    // Subsequent keystrokes for the same selection must NOT re-trigger preloading.
    model.presentation.searchQuery = "fo"
    await model.prepareSearchIfNeeded { preloadCount += 1 }
    model.presentation.searchQuery = "focus"
    await model.prepareSearchIfNeeded { preloadCount += 1 }
    #expect(preloadCount == 1)

    // Search results match identically on Styles, Design, and Accessibility tabs.
    let stylesMatches = InspectorSearch.search(query: "focus", in: model).map(\.id)
    #expect(stylesMatches.contains("A11y:Accessibility"))
    #expect(stylesMatches.contains("A11y:Accessibility audit"))
    #expect(stylesMatches.contains("Code:Force state"))
    model.tab = .design
    #expect(InspectorSearch.search(query: "focus", in: model).map(\.id) == stylesMatches)
    model.tab = .accessibility
    #expect(InspectorSearch.search(query: "focus", in: model).map(\.id) == stylesMatches)
  }

  @Test func scrollToSectionUpdatesTargetAndNonceForRepeatedClicks() {
    let presentation = InspectorPresentation()
    #expect(presentation.scrollTarget == nil)

    presentation.scrollToSection("A11y:Accessibility audit")
    let first = presentation.scrollTarget
    #expect(first?.sectionID == "A11y:Accessibility audit")
    #expect(first?.nonce == 1)

    presentation.scrollToSection("A11y:Accessibility audit")
    let second = presentation.scrollTarget
    #expect(second?.sectionID == "A11y:Accessibility audit")
    #expect(second?.nonce == 2)
    #expect(first != second)

    presentation.dismiss()
    #expect(presentation.scrollTarget == nil)
  }

  @Test func searchReturnsAllMatchesAndCapsScrollableStripHeight() throws {
    let model = InspectorModel(
      target: .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com")!),
      engine: nil)
    model.open()
    defer { model.close() }
    var selection = InspectorPanelTests.fixtureSelection()
    selection.display = "flex"
    try model.receive(selection)
    try model.styles.receive(
      rules: [
        .init(
          id: 0, selector: ".card", source: "/app.css:1",
          declarations: [.init(name: "padding", value: "12px")])
      ],
      computed: [
        .init(name: "display", value: "flex"),
        .init(name: "padding", value: "12px"),
      ],
      selectionID: selection.id, generation: model.documentGeneration)

    // Query "e" matches > 4 sections across Design, Styles, Overlays, and Details.
    let matches = InspectorSearch.search(query: "e", in: model)
    #expect(matches.count > 4)
    #expect(InspectorPanel.searchResultsMaxHeight(matchCount: 0) == 0)
    #expect(InspectorPanel.searchResultsMaxHeight(matchCount: 2) == 52)
    #expect(InspectorPanel.searchResultsMaxHeight(matchCount: matches.count) == 132)
  }

  @Test func searchFindsMatchesAcrossFoldedSectionsAndCompactEdgesFormatsCleanly() throws {
    #expect(InspectorSearch.compactEdges(["8px", "8px", "8px", "8px"]) == "8px")
    #expect(InspectorSearch.compactEdges(["8px", "14px", "8px", "14px"]) == "8px 14px")
    #expect(InspectorSearch.compactEdges(["4px", "8px", "12px", "16px"]) == "4px 8px 12px 16px")

    let model = InspectorModel(
      target: .init(tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com")!),
      engine: nil)
    model.open()
    defer { model.close() }
    var selection = InspectorPanelTests.fixtureSelection()
    selection.display = "flex"
    try model.receive(selection)
    try model.styles.receive(
      rules: [
        .init(
          id: 0, selector: ".btn-primary", source: "/app.css:42",
          declarations: [.init(name: "background", value: "#2563EB")])
      ],
      computed: [
        .init(name: "display", value: "flex"),
        .init(name: "cursor", value: "pointer"),
      ],
      selectionID: selection.id, generation: model.documentGeneration)

    let focusMatches = InspectorSearch.search(query: "focus", in: model)
    #expect(focusMatches.contains { $0.id == "Code:Force state" && $0.detail.contains(":focus") })

    let pointerMatches = InspectorSearch.search(query: "pointer", in: model)
    #expect(pointerMatches.contains { $0.id == "Code:Computed values" })

    let bgMatches = InspectorSearch.search(query: "#2563EB", in: model)
    #expect(bgMatches.contains { $0.id == "Code:Matched rules" })

    // Unified contrast ratio search term in Colors section.
    let contrastRatio = try #require(selection.contrast).magnitude
    let ratioText = InspectorContrastLine.ratioText(contrastRatio)
    #expect(
      InspectorSearch.colorTerms(selection: selection, format: model.colorFormat)
        .contains { $0.contains(ratioText) })
    let contrastMatches = InspectorSearch.search(query: ratioText, in: model)
    #expect(contrastMatches.contains { $0.id == "Design:Colors" })

    // Unified Flex and grid overlay term when selected element is flex/grid.
    let overlayMatches = InspectorSearch.search(query: "Show flex overlay", in: model)
    #expect(overlayMatches.contains { $0.id == "Design:Flex and grid" })

    // Unified Component meta search term.
    let component = InspectorComponentData(
      id: 1, name: "CheckoutButton", source: "/src/CheckoutButton.tsx:18", props: "null",
      state: "null", hooks: "null", truncated: false, note: nil)
    #expect(
      InspectorSearch.componentMetaTerms(component: component).contains(
        "/src/CheckoutButton.tsx:18"))

    model.presentation.searchQuery = "focus"
    #expect(model.presentation.isSearching)
    model.presentation.dismiss()
    #expect(model.presentation.searchQuery.isEmpty)
    #expect(!model.presentation.isSearching)
  }

  @Test func pageToolsDefaultsToConsole() {
    let target = SiteControlTarget(
      tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com")!)
    let inspector = InspectorModel(target: target, engine: nil)
    let developer = DeveloperPageModel(target: target, engine: nil)
    let tools = InspectorPageToolsModel(inspector: inspector, developer: developer)
    #expect(tools.tool == .console)
  }

  @Test func replacingCopyToastCancelsEarlierTimeout() {
    let scheduler = ManualToastScheduler()
    let presentation = InspectorPresentation(toastScheduler: scheduler)
    presentation.copied("CSS selector")
    #expect(scheduler.timeouts.count == 1)
    presentation.copied("XPath")
    #expect(scheduler.timeouts.count == 2)
    #expect(scheduler.timeouts[0].cancelled)
    scheduler.timeouts[0].fire()
    #expect(presentation.toast == "Copied XPath to clipboard")
    scheduler.timeouts[1].fire()
    #expect(presentation.toast == nil)

    presentation.copied("XPath")
    presentation.dismiss()
    #expect(scheduler.timeouts[2].cancelled)
    scheduler.timeouts[2].fire()
    #expect(presentation.toast == nil)
  }
}
