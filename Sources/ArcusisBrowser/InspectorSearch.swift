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

  @MainActor
  static func search(query: String, in model: InspectorModel) -> [InspectorSearchMatch] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    var results: [InspectorSearchMatch] = []

    if let selection = model.selection {
      appendDesignMatches(trimmed, selection: selection, model: model, into: &results)
      appendStyleMatches(trimmed, model: model, into: &results)
    }
    appendOverlayMatches(trimmed, model: model, into: &results)
    appendDetailsMatches(trimmed, model: model, into: &results)
    return results
  }

  @MainActor
  private static func appendDesignMatches(
    _ query: String, selection: InspectorSelection, model: InspectorModel,
    into results: inout [InspectorSearchMatch]
  ) {
    let box = selection.box
    let size =
      "\(InspectorColor.number(box.width.rounded())) × \(InspectorColor.number(box.height.rounded())) px"
    let padding = compactEdges(box.padding)
    let layoutTerms = [
      selection.display.map { "display \($0)" },
      "size \(size)",
      "padding \(padding)",
      "margin \(compactEdges(box.margin))",
      "border \(compactEdges(box.border))",
    ].compactMap { $0 }
    if let hit = firstMatch(query, title: InspectorL10n.string("Layout"), terms: layoutTerms) {
      results.append(
        .init(
          id: "Design:Layout", tab: .design, sectionID: "Layout",
          sectionTitle: InspectorL10n.string("Layout"), detail: hit))
    }

    let font = selection.typography
    if !font.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let fontName =
        selection.renderedFonts.isEmpty
        ? font.family : selection.renderedFonts.joined(separator: ", ")
      let typoTerms = [
        "font \(fontName)",
        "size \(font.size)",
        "weight \(font.weight)",
        "line height \(font.lineHeight)",
        "letter spacing \(font.letterSpacing)",
        font.preview,
      ]
      if let hit = firstMatch(query, title: InspectorL10n.string("Typography"), terms: typoTerms) {
        results.append(
          .init(
            id: "Design:Typography", tab: .design, sectionID: "Typography",
            sectionTitle: InspectorL10n.string("Typography"), detail: hit))
      }
    }

    if !selection.colors.isEmpty {
      var colorTerms = selection.colors.map {
        "\(InspectorL10n.display($0.label)) \($0.value.formatted(model.colorFormat))"
      }
      if let ratio = selection.contrast {
        colorTerms.append("contrast \(InspectorContrastLine.ratioText(ratio))")
      }
      if let hit = firstMatch(query, title: InspectorL10n.string("Colors"), terms: colorTerms) {
        results.append(
          .init(
            id: "Design:Colors", tab: .design, sectionID: "Colors",
            sectionTitle: InspectorL10n.string("Colors"), detail: hit))
      }
    }

    let containerTerms =
      model.layout.containers.map { "\($0.title) \($0.kind.rawValue)" }
      + ["flex", "grid"]
    if let hit = firstMatch(
      query, title: InspectorL10n.string("Flex and grid"), terms: containerTerms)
    {
      results.append(
        .init(
          id: "Design:Flex and grid", tab: .design, sectionID: "Flex and grid",
          sectionTitle: InspectorL10n.string("Flex and grid"), detail: hit))
    }
  }

  @MainActor
  private static func appendOverlayMatches(
    _ query: String, model: InspectorModel, into results: inout [InspectorSearchMatch]
  ) {
    let overlayTerms = InspectorOverlayTool.allCases.map(\.title)
    if let hit = firstMatch(
      query, title: InspectorDetailsL10n.string("Visual overlays"), terms: overlayTerms)
    {
      results.append(
        .init(
          id: "Design:Visual overlays", tab: .design, sectionID: "Visual overlays",
          sectionTitle: InspectorDetailsL10n.string("Visual overlays"), detail: hit))
    }
  }

  @MainActor
  private static func appendStyleMatches(
    _ query: String, model: InspectorModel, into results: inout [InspectorSearchMatch]
  ) {
    let styles = model.styles
    let ruleTerms = styles.rules.flatMap { rule in
      [rule.selector, rule.source] + rule.declarations.map { "\($0.name): \($0.value)" }
    }
    if let hit = firstMatch(query, title: InspectorL10n.string("Matched rules"), terms: ruleTerms) {
      results.append(
        .init(
          id: "Code:Matched rules", tab: .styles, sectionID: "Matched rules",
          sectionTitle: InspectorL10n.string("Matched rules"), detail: hit))
    }

    let exportedTerms = styles.exported.map { "\($0.name): \($0.value)" }
    if let hit = firstMatch(query, title: InspectorL10n.string("Styles"), terms: exportedTerms) {
      results.append(
        .init(
          id: "Code:Styles", tab: .styles, sectionID: "Styles",
          sectionTitle: InspectorL10n.string("Styles"), detail: hit))
    }

    let pseudoHits = InspectorPseudoForce.names
      .map { ":\($0)" }
      .filter { $0.localizedCaseInsensitiveContains(query) }
    if !pseudoHits.isEmpty
      || InspectorL10n.string("Force state").localizedCaseInsensitiveContains(query)
    {
      let detail =
        pseudoHits.isEmpty
        ? InspectorPseudoForce.names.map { ":\($0)" }.joined(separator: " · ")
        : pseudoHits.joined(separator: " · ")
      results.append(
        .init(
          id: "Code:Force state", tab: .styles, sectionID: "Force state",
          sectionTitle: InspectorL10n.string("Force state"), detail: detail))
    }

    let overrideTerms =
      ["override", "important", "inline"]
      + styles.diff.changes.map {
        "\($0.property): \($0.after)"
      }
    if let hit = firstMatch(
      query, title: InspectorL10n.string("Element overrides"), terms: overrideTerms)
    {
      results.append(
        .init(
          id: "Code:Element overrides", tab: .styles, sectionID: "Element overrides",
          sectionTitle: InspectorL10n.string("Element overrides"), detail: hit))
    }

    let computedTerms = styles.computed.map { "\($0.name): \($0.value)" }
    if let hit = firstMatch(
      query, title: InspectorL10n.string("Computed values"), terms: computedTerms)
    {
      results.append(
        .init(
          id: "Code:Computed values", tab: .styles, sectionID: "Computed values",
          sectionTitle: InspectorL10n.string("Computed values"), detail: hit))
    }
  }

  @MainActor
  private static func appendDetailsMatches(
    _ query: String, model: InspectorModel, into results: inout [InspectorSearchMatch]
  ) {
    let details = model.details
    if let tree = details.tree, let framework = tree.framework {
      let nodeNames = tree.nodes.map(\.name)
      let treeTitle = InspectorDetailsL10n.format(
        "%1$@ components", arguments: [.string(framework)])
      if let hit = firstMatch(query, title: treeTitle, terms: nodeNames) {
        results.append(
          .init(
            id: "Component:Components", tab: .component, sectionID: "Components",
            sectionTitle: treeTitle, detail: hit))
      }
      if let comp = details.component {
        if comp.props != "null",
          let hit = firstMatch(
            query, title: InspectorDetailsL10n.string("Props"), terms: [comp.props])
        {
          results.append(
            .init(
              id: "Component:Props", tab: .component, sectionID: "Props",
              sectionTitle: InspectorDetailsL10n.string("Props"), detail: hit))
        }
        if comp.state != "null",
          let hit = firstMatch(
            query, title: InspectorDetailsL10n.string("State"), terms: [comp.state])
        {
          results.append(
            .init(
              id: "Component:State", tab: .component, sectionID: "State",
              sectionTitle: InspectorDetailsL10n.string("State"), detail: hit))
        }
        if comp.hooks != "null",
          let hit = firstMatch(
            query, title: InspectorDetailsL10n.string("Hook state slots"), terms: [comp.hooks])
        {
          results.append(
            .init(
              id: "Component:Hook state slots", tab: .component, sectionID: "Hook state slots",
              sectionTitle: InspectorDetailsL10n.string("Hook state slots"), detail: hit))
        }
      }
    }

    if let a11y = details.accessibility {
      var a11yTerms = [
        "role \(a11y.role)",
        "name \(a11y.name)",
        "tab order \(a11y.tabOrder.map { "\($0) · document" } ?? "Not in sequential order")",
      ]
      a11yTerms.append(contentsOf: a11y.properties.map { "\($0.name) \($0.value)" })
      if let hit = firstMatch(
        query, title: InspectorDetailsL10n.string("Accessibility"), terms: a11yTerms)
      {
        results.append(
          .init(
            id: "A11y:Accessibility", tab: .accessibility, sectionID: "Accessibility",
            sectionTitle: InspectorDetailsL10n.string("Accessibility"), detail: hit))
      }
      let ariaTerms = a11y.aria.map { "\($0.name): \($0.value)" }
      if let hit = firstMatch(
        query, title: InspectorDetailsL10n.string("ARIA attributes"), terms: ariaTerms)
      {
        results.append(
          .init(
            id: "A11y:ARIA attributes", tab: .accessibility, sectionID: "ARIA attributes",
            sectionTitle: InspectorDetailsL10n.string("ARIA attributes"), detail: hit))
      }
      if let hit = firstMatch(
        query, title: InspectorDetailsL10n.string("Checks"), terms: a11y.warnings)
      {
        results.append(
          .init(
            id: "A11y:Checks", tab: .accessibility, sectionID: "Checks",
            sectionTitle: InspectorDetailsL10n.string("Checks"), detail: hit))
      }
    }

    let auditTerms =
      (details.audit.report?.findings.map { "\($0.title) \($0.ruleID) \($0.target)" } ?? [])
      + ["axe", "focus order", "violations"]
    if let hit = firstMatch(
      query, title: InspectorDetailsL10n.string("Accessibility audit"), terms: auditTerms)
    {
      results.append(
        .init(
          id: "A11y:Accessibility audit", tab: .accessibility, sectionID: "Accessibility audit",
          sectionTitle: InspectorDetailsL10n.string("Accessibility audit"), detail: hit))
    }

    if let assets = details.assets {
      let imageTerms = assets.images.map { "\($0.url) \($0.mime ?? "")" }
      if let hit = firstMatch(
        query, title: InspectorDetailsL10n.string("Images"), terms: imageTerms)
      {
        results.append(
          .init(
            id: "Assets:Images", tab: .assets, sectionID: "Images",
            sectionTitle: InspectorDetailsL10n.string("Images"), detail: hit))
      }
      if let svg = assets.svg,
        let hit = firstMatch(query, title: InspectorDetailsL10n.string("SVG"), terms: [svg])
      {
        results.append(
          .init(
            id: "Assets:SVG", tab: .assets, sectionID: "SVG",
            sectionTitle: InspectorDetailsL10n.string("SVG"), detail: hit))
      }
      let fontTerms =
        (model.selection?.pageFonts ?? []) + assets.fonts.map { "\($0.url) \($0.mime)" }
      if let hit = firstMatch(query, title: InspectorDetailsL10n.string("Fonts"), terms: fontTerms)
      {
        results.append(
          .init(
            id: "Assets:Fonts", tab: .assets, sectionID: "Fonts",
            sectionTitle: InspectorDetailsL10n.string("Fonts"), detail: hit))
      }
    }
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
