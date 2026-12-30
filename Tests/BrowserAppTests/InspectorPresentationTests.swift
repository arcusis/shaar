// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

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
    #expect(presentation.codeSections.isEmpty)
    #expect(!presentation.showCodeView)
    #expect(presentation.searchQuery.isEmpty)
    #expect(!presentation.isSearching)
    #expect(!presentation.copyMenuOpen)
    #expect(presentation.toast == nil)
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
