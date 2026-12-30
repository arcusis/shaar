// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

struct InspectorSearchMatch: Identifiable, Equatable {
  let id: String
  let tab: InspectorModel.Tab
  let sectionID: String
  let sectionTitle: String
  let detail: String
}

enum InspectorSearch {
  static func matches(query: String, title: String, terms: [String]) -> Bool {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return true }
    if title.localizedCaseInsensitiveContains(trimmed) { return true }
    return terms.contains { $0.localizedCaseInsensitiveContains(trimmed) }
  }

  // MARK: - Single source of truth for per-section search terms

  @MainActor
  static func layoutTerms(selection: InspectorSelection) -> [String] {
    let box = selection.box
    let size =
      "\(InspectorColor.number(box.width.rounded())) × \(InspectorColor.number(box.height.rounded())) px"
    return [
      selection.display.map { "display \($0)" },
      "size \(size)",
      "padding \(compactEdges(box.padding))",
      "margin \(compactEdges(box.margin))",
      "border \(compactEdges(box.border))",
    ].compactMap { $0 }
  }

  @MainActor
  static func typographyTerms(selection: InspectorSelection) -> [String] {
    let font = selection.typography
    let fontName =
      selection.renderedFonts.isEmpty
      ? font.family : selection.renderedFonts.joined(separator: ", ")
    return [
      "font \(fontName)",
      "size \(font.size)",
      "weight \(font.weight)",
      "line height \(font.lineHeight)",
      "letter spacing \(font.letterSpacing)",
      font.preview,
    ]
  }

  @MainActor
  static func colorTerms(selection: InspectorSelection, format: InspectorColor.Format) -> [String] {
    var terms = selection.colors.map {
      "\(InspectorL10n.display($0.label)) \($0.value.formatted(format))"
    }
    if let ratio = selection.contrast {
      terms.append("contrast \(InspectorContrastLine.ratioText(ratio))")
    } else if selection.contrastLimit != nil {
      terms.append("contrast")
    }
    return terms
  }

  @MainActor
  static func flexAndGridTerms(layout: InspectorLayoutModel, styles: InspectorStylesModel)
    -> [String]
  {
    var terms = layout.containers.map { "\($0.title) \($0.kind.rawValue)" } + ["flex", "grid"]
    if styles.canOverlay {
      let kind = styles.layout.first?.value.contains("grid") == true ? "grid" : "flex"
      terms.append(
        InspectorL10n.format(
          "Show %@ overlay", arguments: [.string(InspectorL10n.string(kind))]))
    }
    return terms
  }

  @MainActor
  static func visualOverlayTerms() -> [String] {
    InspectorOverlayTool.allCases.map(\.title)
  }

  @MainActor
  static func matchedRuleTerms(styles: InspectorStylesModel) -> [String] {
    styles.rules.flatMap { rule in
      [rule.selector, rule.source] + rule.declarations.map { "\($0.name): \($0.value)" }
    }
  }

  @MainActor
  static func exportedStyleTerms(styles: InspectorStylesModel) -> [String] {
    styles.exported.map { "\($0.name): \($0.value)" }
  }

  @MainActor
  static func forceStateTerms() -> [String] {
    InspectorPseudoForce.names.map { ":\($0)" }
  }

  @MainActor
  static func elementOverrideTerms(styles: InspectorStylesModel) -> [String] {
    ["override", "important", "inline"]
      + styles.diff.changes.map { "\($0.property): \($0.after)" }
  }

  @MainActor
  static func computedValueTerms(styles: InspectorStylesModel) -> [String] {
    styles.computed.map { "\($0.name): \($0.value)" }
  }

  @MainActor
  static func componentTreeTerms(tree: InspectorComponentTree) -> [String] {
    tree.nodes.map(\.name)
  }

  @MainActor
  static func componentMetaTerms(component: InspectorComponentData) -> [String] {
    [component.name, component.source].compactMap { $0 }
  }

  @MainActor
  static func jsonSectionTerms(_ json: String) -> [String] {
    [json]
  }

  @MainActor
  static func accessibilityTerms(data: InspectorAccessibilityData) -> [String] {
    [
      "role \(data.role)",
      "name \(data.name)",
      "tab order \(data.tabOrder.map { "\($0) · document" } ?? "Not in sequential order")",
    ] + data.properties.map { "\($0.name) \($0.value)" }
  }

  @MainActor
  static func ariaTerms(data: InspectorAccessibilityData) -> [String] {
    data.aria.map { "\($0.name): \($0.value)" }
  }

  @MainActor
  static func checksTerms(data: InspectorAccessibilityData) -> [String] {
    data.warnings
  }

  @MainActor
  static func accessibilityAuditTerms(audit: InspectorAuditModel) -> [String] {
    (audit.report?.findings.map { "\($0.title) \($0.ruleID) \($0.target)" } ?? [])
      + ["axe", "focus order", "violations"]
  }

  @MainActor
  static func imageTerms(assets: InspectorAssetsData) -> [String] {
    assets.images.map { "\($0.url) \($0.mime ?? "")" }
  }

  @MainActor
  static func svgTerms(_ svg: String) -> [String] {
    [svg]
  }

  @MainActor
  static func fontTerms(selection: InspectorSelection?, assets: InspectorAssetsData) -> [String] {
    (selection?.pageFonts ?? []) + assets.fonts.map { "\($0.url) \($0.mime)" }
  }

  // MARK: - Panel-wide search

  @MainActor
  static func search(query: String, in model: InspectorModel) -> [InspectorSearchMatch] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    var results: [InspectorSearchMatch] = []

    if let selection = model.selection {
      appendDesignMatches(trimmed, selection: selection, model: model, into: &results)
      appendStyleMatches(trimmed, model: model, into: &results)
    }
    appendOverlayMatches(trimmed, into: &results)
    appendDetailsMatches(trimmed, model: model, into: &results)
    return results
  }

  @MainActor
  private static func appendDesignMatches(
    _ query: String, selection: InspectorSelection, model: InspectorModel,
    into results: inout [InspectorSearchMatch]
  ) {
    appendIfMatched(
      query, id: "Design:Layout", tab: .design, sectionID: "Layout",
      title: InspectorL10n.string("Layout"),
      terms: layoutTerms(selection: selection), into: &results)

    if !selection.typography.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      appendIfMatched(
        query, id: "Design:Typography", tab: .design, sectionID: "Typography",
        title: InspectorL10n.string("Typography"),
        terms: typographyTerms(selection: selection), into: &results)
    }

    if !selection.colors.isEmpty {
      appendIfMatched(
        query, id: "Design:Colors", tab: .design, sectionID: "Colors",
        title: InspectorL10n.string("Colors"),
        terms: colorTerms(selection: selection, format: model.colorFormat), into: &results)
    }

    appendIfMatched(
      query, id: "Design:Flex and grid", tab: .design, sectionID: "Flex and grid",
      title: InspectorL10n.string("Flex and grid"),
      terms: flexAndGridTerms(layout: model.layout, styles: model.styles), into: &results)
  }

  @MainActor
  private static func appendOverlayMatches(
    _ query: String, into results: inout [InspectorSearchMatch]
  ) {
    appendIfMatched(
      query, id: "Design:Visual overlays", tab: .design, sectionID: "Visual overlays",
      title: InspectorDetailsL10n.string("Visual overlays"),
      terms: visualOverlayTerms(), into: &results)
  }

  @MainActor
  private static func appendStyleMatches(
    _ query: String, model: InspectorModel, into results: inout [InspectorSearchMatch]
  ) {
    let styles = model.styles
    appendIfMatched(
      query, id: "Code:Matched rules", tab: .styles, sectionID: "Matched rules",
      title: InspectorL10n.string("Matched rules"),
      terms: matchedRuleTerms(styles: styles), into: &results)

    appendIfMatched(
      query, id: "Code:Styles", tab: .styles, sectionID: "Styles",
      title: InspectorL10n.string("Styles"),
      terms: exportedStyleTerms(styles: styles), into: &results)

    let forceTerms = forceStateTerms()
    let pseudoHits = forceTerms.filter { $0.localizedCaseInsensitiveContains(query) }
    if !pseudoHits.isEmpty
      || InspectorL10n.string("Force state").localizedCaseInsensitiveContains(query)
    {
      let detail =
        pseudoHits.isEmpty
        ? forceTerms.joined(separator: " · ")
        : pseudoHits.joined(separator: " · ")
      results.append(
        .init(
          id: "Code:Force state", tab: .styles, sectionID: "Force state",
          sectionTitle: InspectorL10n.string("Force state"), detail: detail))
    }

    appendIfMatched(
      query, id: "Code:Element overrides", tab: .styles, sectionID: "Element overrides",
      title: InspectorL10n.string("Element overrides"),
      terms: elementOverrideTerms(styles: styles), into: &results)

    appendIfMatched(
      query, id: "Code:Computed values", tab: .styles, sectionID: "Computed values",
      title: InspectorL10n.string("Computed values"),
      terms: computedValueTerms(styles: styles), into: &results)
  }

  @MainActor
  private static func appendDetailsMatches(
    _ query: String, model: InspectorModel, into results: inout [InspectorSearchMatch]
  ) {
    let details = model.details
    if let tree = details.tree, let framework = tree.framework {
      let treeTitle = InspectorDetailsL10n.format(
        "%1$@ components", arguments: [.string(framework)])
      appendIfMatched(
        query, id: "Component:Components", tab: .component, sectionID: "Components",
        title: treeTitle,
        terms: componentTreeTerms(tree: tree), into: &results)

      if let comp = details.component {
        appendIfMatched(
          query, id: "Component:Component meta", tab: .component, sectionID: "Component meta",
          title: comp.name,
          terms: componentMetaTerms(component: comp), into: &results)

        if comp.props != "null" {
          appendIfMatched(
            query, id: "Component:Props", tab: .component, sectionID: "Props",
            title: InspectorDetailsL10n.string("Props"),
            terms: jsonSectionTerms(comp.props), into: &results)
        }
        if comp.state != "null" {
          appendIfMatched(
            query, id: "Component:State", tab: .component, sectionID: "State",
            title: InspectorDetailsL10n.string("State"),
            terms: jsonSectionTerms(comp.state), into: &results)
        }
        if comp.hooks != "null" {
          appendIfMatched(
            query, id: "Component:Hook state slots", tab: .component, sectionID: "Hook state slots",
            title: InspectorDetailsL10n.string("Hook state slots"),
            terms: jsonSectionTerms(comp.hooks), into: &results)
        }
      }
    }

    if let a11y = details.accessibility {
      appendIfMatched(
        query, id: "A11y:Accessibility", tab: .accessibility, sectionID: "Accessibility",
        title: InspectorDetailsL10n.string("Accessibility"),
        terms: accessibilityTerms(data: a11y), into: &results)
      appendIfMatched(
        query, id: "A11y:ARIA attributes", tab: .accessibility, sectionID: "ARIA attributes",
        title: InspectorDetailsL10n.string("ARIA attributes"),
        terms: ariaTerms(data: a11y), into: &results)
      appendIfMatched(
        query, id: "A11y:Checks", tab: .accessibility, sectionID: "Checks",
        title: InspectorDetailsL10n.string("Checks"),
        terms: checksTerms(data: a11y), into: &results)
    }

    appendIfMatched(
      query, id: "A11y:Accessibility audit", tab: .accessibility, sectionID: "Accessibility audit",
      title: InspectorDetailsL10n.string("Accessibility audit"),
      terms: accessibilityAuditTerms(audit: details.audit), into: &results)

    if let assets = details.assets {
      appendIfMatched(
        query, id: "Assets:Images", tab: .assets, sectionID: "Images",
        title: InspectorDetailsL10n.string("Images"),
        terms: imageTerms(assets: assets), into: &results)
      if let svg = assets.svg {
        appendIfMatched(
          query, id: "Assets:SVG", tab: .assets, sectionID: "SVG",
          title: InspectorDetailsL10n.string("SVG"),
          terms: svgTerms(svg), into: &results)
      }
      appendIfMatched(
        query, id: "Assets:Fonts", tab: .assets, sectionID: "Fonts",
        title: InspectorDetailsL10n.string("Fonts"),
        terms: fontTerms(selection: model.selection, assets: assets), into: &results)
    }
  }

  private static func appendIfMatched(
    _ query: String, id: String, tab: InspectorModel.Tab, sectionID: String, title: String,
    terms: [String], into results: inout [InspectorSearchMatch]
  ) {
    guard let hit = firstMatch(query, title: title, terms: terms) else { return }
    results.append(
      .init(id: id, tab: tab, sectionID: sectionID, sectionTitle: title, detail: hit))
  }

  private static func firstMatch(_ query: String, title: String, terms: [String]) -> String? {
    if let hit = terms.first(where: { $0.localizedCaseInsensitiveContains(query) }) {
      let trimmed = hit.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.count > 48 ? String(trimmed.prefix(48)) + "…" : trimmed
    }
    if title.localizedCaseInsensitiveContains(query) {
      return title
    }
    return nil
  }

  static func compactEdges(_ edges: [String]) -> String {
    guard edges.count == 4 else { return edges.joined(separator: " ") }
    if edges[0] == edges[1], edges[1] == edges[2], edges[2] == edges[3] {
      return edges[0]
    }
    if edges[0] == edges[2], edges[1] == edges[3] {
      return "\(edges[0]) \(edges[1])"
    }
    return edges.joined(separator: " ")
  }
}
