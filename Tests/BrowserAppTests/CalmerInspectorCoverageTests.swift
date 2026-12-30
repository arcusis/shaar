// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct CalmerInspectorCoverageTests {
  init() { _ = NSApplication.shared }

  // MARK: - Helpers

  private func makeInspector(
    tab: InspectorModel.Tab = .design,
    panelMode: InspectorModel.PanelMode = .element
  ) -> InspectorModel {
    let model = InspectorModel(
      target: .init(
        tabID: UUID(), profileID: UUID(), url: URL(string: "https://example.com/inspect")!),
      engine: nil)
    model.open()
    model.setPanelMode(panelMode)
    model.tab = tab
    return model
  }

  private func makeSelection(
    id: Int = 8,
    locked: Bool = true,
    display: String? = "flex",
    renderedFonts: [String] = ["Inter", "SF Pro"],
    pageFonts: [String] = ["Inter", "JetBrains Mono"],
    contrastLimit: String? = nil
  ) -> InspectorSelection {
    let base = InspectorPanelTests.fixtureSelection(locked: locked, limit: contrastLimit)
    var selection = InspectorSelection(
      id: id, revision: base.revision, locked: locked, tag: base.tag, label: base.label,
      component: base.component, css: base.css, xpath: base.xpath, playwright: base.playwright,
      jsPath: base.jsPath, frames: base.frames, ancestors: base.ancestors, box: base.box,
      typography: base.typography, colors: base.colors, foreground: base.foreground,
      backdrop: base.backdrop, contrastLimit: contrastLimit)
    selection.display = display
    selection.renderedFonts = renderedFonts
    selection.pageFonts = pageFonts
    return selection
  }

  private func populateStyles(
    on model: InspectorModel,
    selectionID: Int,
    displayValue: String = "flex"
  ) throws {
    try model.styles.receive(
      rules: [
        .init(
          id: 1, selector: ".btn-primary", source: "https://example.com/app.css:42",
          declarations: [
            .init(name: "background-color", value: "#2563EB"),
            .init(name: "border-radius", value: "8px"),
          ],
          origin: .author, editable: true, matchText: "background-color: #2563EB;"),
        .init(
          id: 2, selector: "body", source: "https://example.com/base.css:3",
          declarations: [.init(name: "color", value: "#111827")],
          origin: .author, editable: false, matchText: "color: #111827;", note: "Inherited"),
      ],
      computed: [
        .init(name: "display", value: displayValue),
        .init(name: "cursor", value: "pointer"),
        .init(name: "gap", value: "12px"),
      ],
      selectionID: selectionID,
      generation: model.documentGeneration)
  }

  private func populateAllDetails(on model: InspectorModel, selectionID: Int) throws {
    let longJSON = (1...24).map { "  \"field\($0)\": \"value-\($0)\"" }.joined(separator: ",\n")
    let wrappedJSON = "{\n\(longJSON)\n}"
    let tree = InspectorComponentTree(
      framework: "React",
      nodes: [
        .init(id: 1, name: "AppShell", parent: nil, source: "/src/AppShell.tsx:10"),
        .init(id: 2, name: "SaveButton", parent: 1, source: "/src/SaveButton.tsx:24"),
      ],
      selected: 2,
      limit: nil)
    let component = InspectorComponentData(
      id: 2,
      name: "SaveButton",
      source: "/src/SaveButton.tsx:24",
      props: wrappedJSON,
      state: "{\"saving\": false}",
      hooks: "[{\"type\": \"State\", \"value\": true}]",
      truncated: false,
      note: nil)
    try model.details.receive(
      .component(tree, component),
      selectionID: selectionID,
      generation: model.documentGeneration,
      requireActiveTab: false)

    let a11y = InspectorAccessibilityData(
      aria: [
        .init(name: "aria-label", value: "Save changes"),
        .init(name: "aria-pressed", value: "false"),
      ],
      tabOrder: 3,
      tabLimit: false,
      warnings: ["Interactive element contrast is tight."],
      role: "button",
      name: "Save changes",
      nameSource: "attribute",
      ignored: false,
      properties: [
        .init(name: "focusable", value: "true"),
        .init(name: "disabled", value: "false"),
      ])
    try model.details.receive(
      .accessibility(a11y),
      selectionID: selectionID,
      generation: model.documentGeneration,
      requireActiveTab: false)

    let finding = InspectorAuditModel.Finding(
      id: "color-contrast:0",
      ruleID: "color-contrast",
      impact: "serious",
      title: "Elements must meet minimum color contrast ratio thresholds",
      help: "Ensure the contrast between foreground and background colors meets WCAG 2 AA.",
      helpURL: "https://dequeuniversity.com/rules/axe/4.14/color-contrast",
      target: "button.save",
      summary: "Element has insufficient color contrast of 3.2")
    let report = InspectorAuditModel.Report(
      scope: "page",
      violations: 1,
      incomplete: 0,
      findings: [finding],
      truncated: false)
    try model.details.audit.receive(
      report, generation: model.documentGeneration, selectionID: nil)

    let image = InspectorAssetsData.Image(
      index: 0,
      url: "https://example.com/assets/hero-banner.png",
      renderedWidth: 320,
      renderedHeight: 180,
      naturalWidth: 640,
      naturalHeight: 360,
      transferSize: 24_576,
      bodySize: 24_576,
      mime: "image/png",
      frameID: "main")
    let font = InspectorAssetsData.Font(
      url: "https://example.com/fonts/inter.woff2",
      mime: "font/woff2",
      frameID: "main")
    let assets = InspectorAssetsData(
      images: [image],
      svg: "<svg viewBox=\"0 0 24 24\"><path d=\"M2 12h20\"/></svg>",
      svgTruncated: false,
      fonts: [font])
    try model.details.receive(
      .assets(assets),
      selectionID: selectionID,
      generation: model.documentGeneration,
      requireActiveTab: false)
  }

  /// Hosts a SwiftUI view completely offscreen (never ordered front, never steals focus).
  @discardableResult
  private func hostOffscreen<V: View>(
    _ view: V,
    width: CGFloat = 340,
    height: CGFloat = 960,
    scheme: ColorScheme = .light,
    direction: LayoutDirection = .leftToRight
  ) -> CGSize {
    let window = NSWindow(
      contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height),
      styleMask: [],
      backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    let hosted =
      view
      .frame(width: width, height: height)
      .environment(\.colorScheme, scheme)
      .environment(\.layoutDirection, direction)
    let hosting = NSHostingView(rootView: hosted)
    hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
    window.contentView = hosting
    defer {
      window.contentView = nil
      window.close()
    }
    hosting.layoutSubtreeIfNeeded()
    let fit = hosting.fittingSize
    if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
      hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    }
    #expect(!window.isVisible)
    return fit
  }

  // MARK: - Details Caching & Selection State Transitions

  @Test func detailsHasDataTracksSelectionIDAndPreloadedTabsWithoutFlash() throws {
    let model = makeInspector(tab: .design)
    defer { model.close() }
    let first = makeSelection(id: 10)
    try model.receive(first)

    #expect(!model.details.hasData(for: .component, selectionID: first.id))
    #expect(!model.details.hasData(for: .accessibility, selectionID: first.id))
    #expect(!model.details.hasData(for: .assets, selectionID: first.id))

    // Preload all detail tabs while Design tab stays active.
    try populateAllDetails(on: model, selectionID: first.id)

    #expect(model.details.hasData(for: .component, selectionID: first.id))
    #expect(model.details.hasData(for: .accessibility, selectionID: first.id))
    #expect(model.details.hasData(for: .assets, selectionID: first.id))
    #expect(!model.details.hasData(for: .component, selectionID: first.id + 1))

    // Default branch for non-detail tabs checks activeTab.
    #expect(!model.details.hasData(for: .design, selectionID: first.id))

    // Switching tabs should immediately report cached data (no "Reading details…" flash).
    model.tab = .accessibility
    #expect(model.details.hasData(for: .accessibility, selectionID: first.id))
    model.tab = .assets
    #expect(model.details.hasData(for: .assets, selectionID: first.id))
    model.tab = .component
    #expect(model.details.hasData(for: .component, selectionID: first.id))

    // Switching to a new locked selection invalidates old selectionID match.
    let second = makeSelection(id: 11)
    try model.receive(second)
    #expect(!model.details.hasData(for: .component, selectionID: second.id))
    #expect(!model.details.hasData(for: .accessibility, selectionID: second.id))
    #expect(!model.details.hasData(for: .assets, selectionID: second.id))
  }

  @Test func detailsReceiveEnforcesActiveTabGenerationAndSelectionGuards() throws {
    let model = makeInspector(tab: .design)
    defer { model.close() }
    let selection = makeSelection(id: 20)
    try model.receive(selection)

    let a11y = InspectorAccessibilityData(
      aria: [], tabOrder: nil, tabLimit: false, warnings: [], role: "generic",
      name: "", nameSource: nil, ignored: false, properties: [])

    // requireActiveTab: true rejects when current tab is .design.
    #expect(throws: CancellationError.self) {
      try model.details.receive(
        .accessibility(a11y), selectionID: selection.id, generation: model.documentGeneration,
        requireActiveTab: true)
    }

    // requireActiveTab: false succeeds on another tab without changing activeTab.
    try model.details.receive(
      .accessibility(a11y), selectionID: selection.id, generation: model.documentGeneration,
      requireActiveTab: false)
    #expect(model.details.accessibility != nil)
    #expect(model.details.activeTab == .component)

    // Stale generation is rejected even when requireActiveTab is false.
    let oldGeneration = model.documentGeneration
    model.documentChanged(url: URL(string: "https://example.com/other")!, committed: true)
    #expect(throws: CancellationError.self) {
      try model.details.receive(
        .accessibility(a11y), selectionID: selection.id, generation: oldGeneration,
        requireActiveTab: false)
    }
  }

  @Test func prepareSearchIfNeededGuardsAndResetsOnSelectionOrDocumentChange() async throws {
    let model = makeInspector(tab: .design)
    defer { model.close() }

    var calls = 0
    // Not searching -> no preload.
    await model.prepareSearchIfNeeded { calls += 1 }
    #expect(calls == 0)

    // Searching but no selection -> no preload.
    model.presentation.searchQuery = "button"
    await model.prepareSearchIfNeeded { calls += 1 }
    #expect(calls == 0)

    // Unlocked selection -> no preload.
    try model.receive(makeSelection(id: 30, locked: false))
    await model.prepareSearchIfNeeded { calls += 1 }
    #expect(calls == 0)

    // Locked selection -> preloads once per (selectionID, generation).
    try model.receive(makeSelection(id: 30, locked: true))
    await model.prepareSearchIfNeeded { calls += 1 }
    await model.prepareSearchIfNeeded { calls += 1 }
    #expect(calls == 1)

    // Explicit reset allows preload again for same selection.
    model.presentation.resetSearchPreload()
    await model.prepareSearchIfNeeded { calls += 1 }
    #expect(calls == 2)

    // New selection triggers preload again.
    try model.receive(makeSelection(id: 31, locked: true))
    await model.prepareSearchIfNeeded { calls += 1 }
    #expect(calls == 3)

    // Closed inspector skips preload.
    model.close()
    await model.prepareSearchIfNeeded { calls += 1 }
    #expect(calls == 3)
  }

  // MARK: - Presentation & Find Routing

  @Test func presentationSectionCollapseSearchOverridesAndScrollTargets() {
    let presentation = InspectorPresentation()
    #expect(!presentation.isSearching)
    #expect(presentation.trimmedSearchQuery.isEmpty)

    // Normal mode toggling updates collapsedSections.
    #expect(!presentation.isSectionCollapsed("Design:Layout", searchMatches: false))
    presentation.toggleSection("Design:Layout", currentlyCollapsed: false)
    #expect(presentation.isSectionCollapsed("Design:Layout", searchMatches: false))
    presentation.toggleSection("Design:Layout", currentlyCollapsed: true)
    #expect(!presentation.isSectionCollapsed("Design:Layout", searchMatches: false))

    // Searching auto-expands matching sections and collapses non-matching ones.
    presentation.searchQuery = "  padding  "
    #expect(presentation.isSearching)
    #expect(presentation.trimmedSearchQuery == "padding")
    #expect(!presentation.isSectionCollapsed("Design:Layout", searchMatches: true))
    #expect(presentation.isSectionCollapsed("Design:Colors", searchMatches: false))

    // Toggling while searching stores searchExpandedOverrides without mutating collapsedSections.
    presentation.toggleSection("Design:Colors", currentlyCollapsed: true)
    #expect(!presentation.isSectionCollapsed("Design:Colors", searchMatches: false))
    presentation.toggleSection("Design:Layout", currentlyCollapsed: false)
    #expect(presentation.isSectionCollapsed("Design:Layout", searchMatches: true))

    // Changing search query clears overrides.
    presentation.searchQuery = "margin"
    #expect(presentation.searchExpandedOverrides.isEmpty)

    // Focus nonce and scroll target increment cleanly.
    let beforeFocus = presentation.searchFocusNonce
    presentation.requestSearchFocus()
    #expect(presentation.searchFocusNonce == beforeFocus + 1)

    presentation.scrollToSection("Design:Layout")
    let firstTarget = presentation.scrollTarget
    presentation.scrollToSection("Code:Computed values")
    #expect(presentation.scrollTarget?.sectionID == "Code:Computed values")
    #expect(presentation.scrollTarget != firstTarget)

    // Dismiss resets all transient search/scroll/menu state.
    presentation.copyMenuOpen = true
    presentation.isSearchFocused = true
    presentation.dismiss()
    #expect(!presentation.copyMenuOpen)
    #expect(!presentation.isSearchFocused)
    #expect(presentation.searchQuery.isEmpty)
    #expect(presentation.scrollTarget == nil)
  }

  @Test func findRoutingHandlesResponderGeometryAndPanelModes() {
    let model = makeInspector(tab: .design, panelMode: .element)
    defer { model.close() }

    let window = NSWindow(
      contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 400),
      styleMask: [],
      backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let inspectorAnchor = NSView(frame: NSRect(x: 300, y: 0, width: 300, height: 400))
    let childInside = NSView(frame: NSRect(x: 10, y: 10, width: 100, height: 30))
    let siblingInside = NSView(frame: NSRect(x: 320, y: 40, width: 120, height: 30))
    let pageViewOutside = NSView(frame: NSRect(x: 20, y: 40, width: 200, height: 300))
    inspectorAnchor.addSubview(childInside)
    root.addSubview(inspectorAnchor)
    root.addSubview(siblingInside)
    root.addSubview(pageViewOutside)
    window.contentView = root
    defer {
      window.contentView = nil
      window.close()
    }

    model.presentation.hostView = inspectorAnchor

    // Descendant inside inspector -> true.
    #expect(
      InspectorFindRouting.isResponderInsideInspector(
        childInside, inspectorView: inspectorAnchor, searchFocused: false))
    // Sibling whose center lies within inspector bounds -> true.
    #expect(
      InspectorFindRouting.isResponderInsideInspector(
        siblingInside, inspectorView: inspectorAnchor, searchFocused: false))
    // Ancestor/root view -> rejected (never falsely counts as inside).
    #expect(
      !InspectorFindRouting.isResponderInsideInspector(
        root, inspectorView: inspectorAnchor, searchFocused: false))
    // Page view outside inspector bounds -> false.
    #expect(
      !InspectorFindRouting.isResponderInsideInspector(
        pageViewOutside, inspectorView: inspectorAnchor, searchFocused: false))
    // searchFocused override -> true even without responder.
    #expect(
      InspectorFindRouting.isResponderInsideInspector(
        nil, inspectorView: nil, searchFocused: true))

    // Route find when searchFocused is true in .element mode.
    model.presentation.isSearchFocused = true
    let nonceBefore = model.presentation.searchFocusNonce
    #expect(InspectorFindRouting.routeFind(inspector: model, window: window))
    #expect(model.presentation.searchFocusNonce == nonceBefore + 1)

    // In .page mode, find does NOT route to element inspector search.
    model.setPanelMode(.page)
    #expect(!InspectorFindRouting.shouldRouteFindToInspector(model, window: window))
    #expect(!InspectorFindRouting.routeFind(inspector: model, window: window))

    // Closed inspector does not route find.
    model.setPanelMode(.element)
    model.close()
    #expect(!InspectorFindRouting.shouldRouteFindToInspector(model, window: window))
  }

  // MARK: - Panel-Wide Search Coverage

  @Test func searchCoversAllTabsTruncatesLongMatchesAndPreservesAcrossTabSwitches() throws {
    let model = makeInspector(tab: .design)
    defer { model.close() }
    let selection = makeSelection(id: 40, display: "grid")
    try model.receive(selection)
    try populateStyles(on: model, selectionID: selection.id, displayValue: "grid")
    try populateAllDetails(on: model, selectionID: selection.id)

    // Empty / whitespace queries return no results, while InspectorSearch.matches returns true.
    #expect(InspectorSearch.search(query: "   ", in: model).isEmpty)
    #expect(InspectorSearch.matches(query: "  ", title: "Layout", terms: []))
    #expect(InspectorSearch.matches(query: "layout", title: "Layout", terms: []))
    #expect(!InspectorSearch.matches(query: "zzz-missing", title: "Layout", terms: ["abc"]))

    // compactEdges handles all cardinalities including non-4.
    #expect(InspectorSearch.compactEdges(["4px", "4px", "4px", "4px"]) == "4px")
    #expect(InspectorSearch.compactEdges(["4px", "8px", "4px", "8px"]) == "4px 8px")
    #expect(InspectorSearch.compactEdges(["1px", "2px", "3px", "4px"]) == "1px 2px 3px 4px")
    #expect(InspectorSearch.compactEdges(["4px", "8px"]) == "4px 8px")

    // Design tab matches: Layout, Typography (renderedFonts), Colors, Flex and grid (grid overlay), Visual overlays.
    #expect(
      InspectorSearch.search(query: "Inter", in: model).contains { $0.id == "Design:Typography" })
    #expect(
      InspectorSearch.search(query: "Show grid overlay", in: model).contains {
        $0.id == "Design:Flex and grid"
      })
    #expect(
      InspectorSearch.search(query: "Visual overlays", in: model).contains {
        $0.id == "Design:Visual overlays"
      })

    // Styles tab matches: Matched rules, Styles, Force state (by title AND by pseudo), Element overrides, Computed values.
    #expect(
      InspectorSearch.search(query: "Force state", in: model).contains {
        $0.id == "Code:Force state" && $0.detail.contains(":hover")
      })
    #expect(
      InspectorSearch.search(query: "override", in: model).contains {
        $0.id == "Code:Element overrides"
      })
    #expect(
      InspectorSearch.search(query: "pointer", in: model).contains {
        $0.id == "Code:Computed values"
      })

    // Component tab matches: Components, Component meta, Props, State, Hook state slots.
    #expect(
      InspectorSearch.search(query: "AppShell", in: model).contains {
        $0.id == "Component:Components"
      })
    #expect(
      InspectorSearch.search(query: "SaveButton.tsx", in: model).contains {
        $0.id == "Component:Component meta"
      })
    #expect(
      InspectorSearch.search(query: "field12", in: model).contains { $0.id == "Component:Props" })
    #expect(
      InspectorSearch.search(query: "saving", in: model).contains { $0.id == "Component:State" })
    #expect(
      InspectorSearch.search(query: "State", in: model).contains {
        $0.id == "Component:Hook state slots"
      })

    // Accessibility tab matches: Accessibility, ARIA, Checks, Audit (long hit truncated to 48 + "…").
    #expect(
      InspectorSearch.search(query: "aria-pressed", in: model).contains {
        $0.id == "A11y:ARIA attributes"
      })
    #expect(
      InspectorSearch.search(query: "contrast is tight", in: model).contains {
        $0.id == "A11y:Checks"
      })
    let auditHit = try #require(
      InspectorSearch.search(query: "minimum color contrast", in: model).first {
        $0.id == "A11y:Accessibility audit"
      })
    #expect(auditHit.detail.hasSuffix("…"))
    #expect(auditHit.detail.count == 49)

    // Assets tab matches: Images, SVG, Fonts.
    #expect(
      InspectorSearch.search(query: "hero-banner.png", in: model).contains {
        $0.id == "Assets:Images"
      })
    #expect(
      InspectorSearch.search(query: "viewBox", in: model).contains { $0.id == "Assets:SVG" })
    #expect(
      InspectorSearch.search(query: "inter.woff2", in: model).contains { $0.id == "Assets:Fonts" })

    // Switching tabs preserves presentation.searchQuery and yields identical matches.
    model.presentation.searchQuery = "Save"
    let baseline = InspectorSearch.search(query: model.presentation.searchQuery, in: model)
    for tab in InspectorModel.Tab.allCases {
      model.tab = tab
      #expect(model.presentation.searchQuery == "Save")
      #expect(InspectorSearch.search(query: model.presentation.searchQuery, in: model) == baseline)
    }

    // Color terms when contrastLimit is present (no numeric contrast).
    let limited = makeSelection(id: 41, contrastLimit: "Complex background")
    #expect(
      InspectorSearch.colorTerms(selection: limited, format: .hex).contains("contrast"))
  }

  // MARK: - Offscreen SwiftUI View Hosting (Light, Dark, Hebrew RTL)

  @Test func offscreenHostsDesignAndStylesPanelsAcrossLightDarkAndRTL() throws {
    let model = makeInspector(tab: .design)
    defer { model.close() }
    let selection = makeSelection(id: 50, display: "flex")
    try model.receive(selection)
    try populateStyles(on: model, selectionID: selection.id, displayValue: "flex")
    try populateAllDetails(on: model, selectionID: selection.id)

    // Design tab: Light, Dark, Hebrew RTL (list mode + code mode + collapsed summaries + search strip).
    let lightSize = hostOffscreen(
      InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
    #expect(lightSize.width > 0 && lightSize.height > 0)

    model.presentation.showCodeView = true
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .dark, direction: .leftToRight)

    // Collapse sections to exercise collapsed summary labels in Design tab.
    model.presentation.showCodeView = false
    model.presentation.collapsedSections = [
      "Design:Layout", "Design:Typography", "Design:Colors", "Design:Flex and grid",
      "Design:Visual overlays",
    ]
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .rightToLeft)

    // Active search strip with matches + active search strip with zero matches.
    model.presentation.collapsedSections.removeAll()
    model.presentation.searchQuery = "Save"
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
    model.presentation.searchQuery = "zzz-no-match-anywhere"
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .dark, direction: .rightToLeft)
    model.presentation.searchQuery = ""

    // Styles tab: expanded + collapsed summaries + code view + Light/Dark/RTL.
    model.tab = .styles
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
    model.presentation.showCodeView = true
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .dark, direction: .rightToLeft)
    model.presentation.showCodeView = false
    model.presentation.collapsedSections = [
      "Code:Matched rules", "Code:Styles", "Code:Force state",
      "Code:Element overrides", "Code:Computed values",
    ]
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)

    // Styles tab unlocked state.
    try model.receive(makeSelection(id: 50, locked: false))
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
  }

  @Test func offscreenHostsDetailsTabsAuditAssetsAndPageModeAcrossThemesAndRTL() throws {
    let model = makeInspector(tab: .component)
    defer { model.close() }
    let selection = makeSelection(id: 60)
    try model.receive(selection)

    // Loading state before details are populated ("Reading details…").
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)

    // Populate all details so hasData(for:selectionID:) is true for every details tab.
    try populateAllDetails(on: model, selectionID: selection.id)

    // Component tab (populated React tree + 20-line JSON truncation + collapsed summaries).
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .dark, direction: .rightToLeft)
    model.presentation.collapsedSections = [
      "Component:Components", "Component:Component meta", "Component:Props",
      "Component:State", "Component:Hook state slots",
    ]
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
    model.presentation.collapsedSections.removeAll()

    // Accessibility tab (populated ARIA, checks, properties, and audit findings + scroll target).
    model.tab = .accessibility
    model.presentation.scrollToSection("A11y:Accessibility audit")
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .dark, direction: .rightToLeft)

    // Assets tab (images, SVG, fonts).
    model.tab = .assets
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .dark, direction: .rightToLeft)

    // Notes tab & Page mode (console default).
    model.tab = .notes
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
    model.setPanelMode(.page)
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .dark, direction: .rightToLeft)

    // Empty / unlocked details states (no ARIA, no warnings, no images, no audit report).
    let emptyModel = makeInspector(tab: .accessibility)
    defer { emptyModel.close() }
    let emptySel = makeSelection(id: 61, locked: true, pageFonts: [])
    try emptyModel.receive(emptySel)
    try emptyModel.details.receive(
      .accessibility(
        InspectorAccessibilityData(
          aria: [], tabOrder: nil, tabLimit: false, warnings: [], role: "generic",
          name: "", nameSource: nil, ignored: false, properties: [])),
      selectionID: emptySel.id, generation: emptyModel.documentGeneration, requireActiveTab: false)
    try emptyModel.details.receive(
      .assets(InspectorAssetsData(images: [], svg: nil, svgTruncated: false, fonts: [])),
      selectionID: emptySel.id, generation: emptyModel.documentGeneration, requireActiveTab: false)
    _ = hostOffscreen(InspectorPanel(model: emptyModel), scheme: .light, direction: .leftToRight)
    emptyModel.tab = .assets
    _ = hostOffscreen(InspectorPanel(model: emptyModel), scheme: .dark, direction: .leftToRight)
  }

  @Test func offscreenHostsStandaloneInspectorComponentsAndBoxModel() {
    let model = makeInspector(tab: .design)
    defer { model.close() }
    let box = makeSelection(id: 70).box

    // Unified key-value rows, swatches (opaque vs semi-transparent), pseudo controls, box model, overlays.
    let stack = VStack(spacing: 8) {
      InspectorProperty("Display", value: "flex") { _ in }
      InspectorProperty("Long Value", value: String(repeating: "abcdef0123456789", count: 4)) { _ in
      }
      InspectorSwatch(
        swatch: .init(label: "Text", value: .init(css: "#000000", rgba: [0, 0, 0, 1])),
        format: .hex
      ) { _ in }
      InspectorSwatch(
        swatch: .init(label: "Border", value: .init(css: "rgba(0,0,0,0.5)", rgba: [0, 0, 0, 0.5])),
        format: .rgb
      ) { _ in }
      InspectorPseudoForceControls(forced: ["hover", "focus"], showHeading: true) { _ in }
      InspectorPseudoForceControls(forced: ["active"], showHeading: false) { _ in }
      InspectorBoxModel(box: box)
      InspectorOverlayControls(inspector: model, model: model.details.overlays, showTrigger: true)
      InspectorOverlayControls(inspector: model, model: model.details.overlays, showTrigger: false)
    }
    .environment(\.inspectorPresentation, model.presentation)
    .environment(\.inspectorSectionScope, "Design")

    let lightFit = hostOffscreen(stack, scheme: .light, direction: .leftToRight)
    let darkFit = hostOffscreen(stack, scheme: .dark, direction: .rightToLeft)
    #expect(lightFit.height > 0 && darkFit.height > 0)
  }

  @Test func offscreenHostsPageToolsOverlaysPopoverAndCopyToastOverlays() throws {
    let model = makeInspector(tab: .design)
    defer { model.close() }

    // Panel with no selection yet.
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)

    let selection = makeSelection(id: 80, display: "grid")
    try model.receive(selection)
    try populateStyles(on: model, selectionID: selection.id, displayValue: "grid")

    // Copy menu overlay + toast overlay in Light and Dark RTL.
    model.presentation.copyMenuOpen = true
    model.presentation.copied("CSS")
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .dark, direction: .rightToLeft)

    // Escape progression: copy menu -> search -> close.
    model.presentation.searchQuery = "grid"
    #expect(InspectorPanel.handleEscape(for: model) == .closedCopyMenu)
    #expect(!model.presentation.copyMenuOpen)
    #expect(InspectorPanel.handleEscape(for: model) == .clearedSearch)
    #expect(model.presentation.searchQuery.isEmpty)

    // Header popover & static helpers.
    #expect(InspectorPanel.HeaderPopover.visualOverlays.id == "visualOverlays")
    #expect(
      InspectorPanel.agentIndicatorState(connected: false, revocationUnconfirmed: false) == .hidden)
    #expect(
      InspectorPanel.agentIndicatorState(connected: true, revocationUnconfirmed: false)
        == .connected)
    #expect(
      InspectorPanel.agentIndicatorState(connected: true, revocationUnconfirmed: true) == .warning)
    #expect(
      InspectorPanel.allowsDOMNavigation(
        panelMode: .element, tab: .design, copyMenuOpen: false, searchFocused: false))
    #expect(
      !InspectorPanel.allowsDOMNavigation(
        panelMode: .element, tab: .notes, copyMenuOpen: false, searchFocused: false))
    #expect(
      !InspectorPanel.allowsDOMNavigation(
        panelMode: .element, tab: .design, copyMenuOpen: false, searchFocused: true))

    // Visual overlays popover standalone in Light & Dark.
    _ = hostOffscreen(
      InspectorOverlaysPopover(inspector: model, model: model.details.overlays) {},
      scheme: .light, direction: .leftToRight)
    _ = hostOffscreen(
      InspectorOverlaysPopover(inspector: model, model: model.details.overlays) {},
      scheme: .dark, direction: .rightToLeft)

    // Page mode defaults to Console and hosts every Page tool cleanly offscreen.
    model.setPanelMode(.page)
    if let pageTools = model.pageTools {
      #expect(pageTools.tool == .console)
      for tool in InspectorPageToolsModel.Tool.allCases {
        pageTools.tool = tool
        _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
      }
      pageTools.tool = .console
    }
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .dark, direction: .rightToLeft)

    #expect(InspectorPanel.handleEscape(for: model) == .closedInspector)
    #expect(!model.isOpen)
  }

  @Test func offscreenHostsEdgeStatesTruncatedAssetsIgnoredA11yAndAllAuditImpacts() throws {
    let model = makeInspector(tab: .styles)
    defer { model.close() }
    let selection = makeSelection(id: 90, display: "block", renderedFonts: [])
    try model.receive(selection)

    // Styles tab loading state (selectedID != selection.id).
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)

    // Component tab with no framework detected.
    model.tab = .component
    let noFramework = InspectorComponentTree(
      framework: nil, nodes: [], selected: nil, limit: "No supported framework detected.")
    try model.details.receive(
      .component(noFramework, nil),
      selectionID: selection.id, generation: model.documentGeneration, requireActiveTab: false)
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)

    // Accessibility tab with ignored node, tabLimit, and findings across all 5 impact groups.
    model.tab = .accessibility
    let ignoredA11y = InspectorAccessibilityData(
      aria: [.init(name: "aria-hidden", value: "true")],
      tabOrder: nil, tabLimit: true,
      warnings: ["Element is hidden from assistive technology."],
      role: "none", name: "", nameSource: nil, ignored: true, properties: [])
    try model.details.receive(
      .accessibility(ignoredA11y),
      selectionID: selection.id, generation: model.documentGeneration, requireActiveTab: false)

    let impacts = ["critical", "serious", "moderate", "minor", "unknown"]
    let findings = impacts.enumerated().map { idx, impact in
      InspectorAuditModel.Finding(
        id: "rule-\(idx):0", ruleID: "rule-\(idx)", impact: impact,
        title: "Finding for \(impact)", help: "Fix \(impact) issue.",
        helpURL: "https://example.com/rules/\(idx)", target: idx == 4 ? "" : "#node-\(idx)",
        summary: "Summary for \(impact)")
    }
    let report = InspectorAuditModel.Report(
      scope: "page", violations: 5, incomplete: 1, findings: findings, truncated: true)
    try model.details.audit.receive(
      report, generation: model.documentGeneration, selectionID: nil)
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .dark, direction: .rightToLeft)

    // Assets tab with truncated SVG.
    model.tab = .assets
    let truncatedAssets = InspectorAssetsData(
      images: [],
      svg: "<svg><rect width=\"10\" height=\"10\"/></svg>",
      svgTruncated: true,
      fonts: [])
    try model.details.receive(
      .assets(truncatedAssets),
      selectionID: selection.id, generation: model.documentGeneration, requireActiveTab: false)
    _ = hostOffscreen(InspectorPanel(model: model), scheme: .light, direction: .leftToRight)
  }

  @Test func auditSummaryUsesProperSingularDualAndPluralForms() {
    #expect(
      InspectorAuditView.auditSummary(violations: 1, elements: 1, language: .english)
        == "1 violation · 1 element")
    #expect(
      InspectorAuditView.auditSummary(violations: 2, elements: 2, language: .english)
        == "2 violations · 2 elements")
    #expect(
      InspectorAuditView.auditSummary(violations: 1, elements: 3, language: .english)
        == "1 violation · 3 elements")
    #expect(
      InspectorAuditView.auditSummary(violations: 0, elements: 0, language: .english)
        == "0 violations · 0 elements")

    #expect(
      InspectorAuditView.auditSummary(violations: 1, elements: 1, language: .hebrew)
        == "\u{2068}הפרה אחת\u{2069} · \u{2068}אלמנט אחד\u{2069}")
    #expect(
      InspectorAuditView.auditSummary(violations: 2, elements: 2, language: .hebrew)
        == "\u{2068}שתי הפרות\u{2069} · \u{2068}שני אלמנטים\u{2069}")
    #expect(
      InspectorAuditView.auditSummary(violations: 3, elements: 5, language: .hebrew)
        == "\u{2068}3 הפרות\u{2069} · \u{2068}5 אלמנטים\u{2069}")
  }
}
