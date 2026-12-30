// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct InspectorDesignView: View {
  @Bindable var model: InspectorModel
  let selection: InspectorSelection
  private var layoutCSS: String {
    let box = selection.box
    return [
      selection.display.map { "display: \($0);" },
      "width: \(InspectorColor.number(box.width))px;",
      "height: \(InspectorColor.number(box.height))px;",
      "margin: \(box.margin.joined(separator: " "));",
      "border-width: \(box.border.joined(separator: " "));",
      "padding: \(box.padding.joined(separator: " "));",
    ].compactMap { $0 }.joined(separator: "\n")
  }
  private var typographyCSS: String {
    let font = selection.typography
    return
      "font-family: \(font.family);\nfont-weight: \(font.weight);\nfont-size: \(font.size);\nline-height: \(font.lineHeight);\nletter-spacing: \(font.letterSpacing);"
  }
  private var colorsCSS: String {
    selection.colors.map {
      let property =
        $0.label == "Text"
        ? "color"
        : $0.label == "Background"
          ? "background-color"
          : $0.label == "Border"
            ? "border-color"
            : $0.label.lowercased().replacingOccurrences(of: " ", with: "-") + "-color"
      return property + ": " + $0.value.formatted(model.colorFormat) + ";"
    }.joined(separator: "\n")
  }
  private var boxEdit: ((String, String) -> Void)? {
    guard selection.locked else { return nil }
    return { property, value in
      Task { await model.styles.edit(property: property, value: value, important: false) }
    }
  }

  private var sizeValue: String {
    "\(InspectorColor.number(selection.box.width.rounded())) × \(InspectorColor.number(selection.box.height.rounded())) px"
  }
  private var paddingValue: String {
    InspectorSearch.compactEdges(selection.box.padding)
  }
  private var fontName: String {
    selection.renderedFonts.isEmpty
      ? selection.typography.family : selection.renderedFonts.joined(separator: ", ")
  }
  private var overlaysSummary: String {
    let activeCount =
      model.details.overlays.layers.count
      + (model.details.overlays.panel == nil ? 0 : 1)
    if activeCount == 0 { return InspectorL10n.string("Off") }
    return InspectorL10n.format("%@ active", arguments: [.string(String(activeCount))])
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        InspectorSection(
          InspectorL10n.string("Layout"), id: "Layout",
          searchTerms: [
            selection.display.map { "display \($0)" },
            "size \(sizeValue)",
            "padding \(paddingValue)",
            "margin \(InspectorSearch.compactEdges(selection.box.margin))",
            "border \(InspectorSearch.compactEdges(selection.box.border))",
          ].compactMap { $0 },
          copy: { model.copy(layoutCSS, label: "layout") },
          code: layoutCSS
        ) {
          VStack(spacing: 2) {
            if let display = selection.display {
              InspectorProperty(
                InspectorL10n.string("Display"), value: display
              ) { model.copy($0, label: "display") }
            }
            InspectorProperty(
              InspectorL10n.string("Size"), value: sizeValue
            ) { model.copy($0, label: "size") }
            InspectorProperty(
              InspectorL10n.string("Padding"), value: paddingValue
            ) { model.copy($0, label: "padding") }
            InspectorBoxModel(box: selection.box, edit: boxEdit) { region, index, active in
              model.highlightEdge(region, index, active: active)
            }.padding(.top, 6)
            if let failure = model.styles.failure {
              Text(InspectorL10n.display(failure)).font(.system(size: 11)).foregroundStyle(
                .secondary
              )
              .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
        if !selection.typography.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          InspectorSection(
            InspectorL10n.string("Typography"), id: "Typography",
            searchTerms: [
              "font \(fontName)",
              "size \(selection.typography.size)",
              "weight \(selection.typography.weight)",
              "line height \(selection.typography.lineHeight)",
              "letter spacing \(selection.typography.letterSpacing)",
              selection.typography.preview,
            ],
            copy: { model.copy(typographyCSS, label: "typography") },
            code: typographyCSS
          ) {
            VStack(spacing: 4) {
              Text(selection.typography.preview)
                .font(.custom(previewFont, size: 16).weight(previewWeight)).lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading).padding(8)
                .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 5))
                .padding(.bottom, 4)
              InspectorProperty(InspectorL10n.string("Font"), value: fontName) {
                model.copy($0, label: "Font")
              }
              InspectorProperty(
                InspectorL10n.string("Size / Weight"),
                value: "\(selection.typography.size) · \(selection.typography.weight)"
              ) { model.copy($0, label: "Size / Weight") }
              InspectorProperty(
                InspectorL10n.string("Line height"), value: selection.typography.lineHeight
              ) { model.copy($0, label: "Line height") }
              if selection.typography.letterSpacing != "normal",
                selection.typography.letterSpacing != "0px"
              {
                InspectorProperty(
                  InspectorL10n.string("Letter spacing"), value: selection.typography.letterSpacing
                ) { model.copy($0, label: "Letter spacing") }
              }
            }
          }
        }
        if !selection.colors.isEmpty {
          InspectorSection(
            InspectorL10n.string("Colors"), id: "Colors",
            searchTerms: selection.colors.map {
              "\(InspectorL10n.display($0.label)) \($0.value.formatted(model.colorFormat))"
            } + ["contrast"],
            copy: { model.copy(colorsCSS, label: "colors") },
            code: colorsCSS,
            format: $model.colorFormat
          ) {
            VStack(spacing: 2) {
              ForEach(selection.colors) { swatch in
                InspectorSwatch(swatch: swatch, format: model.colorFormat) {
                  model.copy($0, label: "color")
                }
              }
              if !selection.typography.preview.isEmpty {
                InspectorContrastLine(selection: selection).padding(.top, 4)
              }
            }
          }
        }
        InspectorLayoutSection(model: model.layout, generation: model.documentGeneration)
        InspectorSection(
          InspectorDetailsL10n.string("Visual overlays"), id: "Visual overlays",
          summary: overlaysSummary,
          searchTerms: InspectorOverlayTool.allCases.map(\.title)
        ) {
          InspectorOverlayControls(inspector: model, model: model.details.overlays)
            .padding(.horizontal, -12).padding(.vertical, -8)
        }
      }
    }.scrollBounceBehavior(.basedOnSize)
  }

  private var previewFont: String {
    selection.renderedFonts.first ?? selection.typography.family.components(separatedBy: ",").first?
      .trimmingCharacters(
        in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
      ?? "System"
  }

  private var previewWeight: Font.Weight {
    guard let weight = Double(selection.typography.weight), weight.isFinite else { return .regular }
    switch weight {
    case ..<150: return .ultraLight
    case ..<250: return .thin
    case ..<350: return .light
    case ..<450: return .regular
    case ..<550: return .medium
    case ..<650: return .semibold
    case ..<750: return .bold
    case ..<850: return .heavy
    default: return .black
    }
  }
}
