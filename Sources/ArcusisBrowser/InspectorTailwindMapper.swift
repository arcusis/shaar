// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Suggest default-theme utilities only for exact steps. Keep custom values in CSS units.
enum InspectorTailwindMapper {
  private static let spacing = [
    "padding": "p", "padding-top": "pt", "padding-bottom": "pb", "padding-left": "pl",
    "padding-right": "pr", "margin": "m", "margin-top": "mt", "margin-bottom": "mb",
    "margin-left": "ml", "margin-right": "mr", "gap": "gap", "row-gap": "gap-y",
    "column-gap": "gap-x", "line-height": "leading",
  ]
  private static let steps: Set<Int> = [
    0, 2, 4, 6, 8, 10, 12, 14, 16, 20, 24, 28, 32, 36, 40, 44, 48, 56, 64, 80, 96,
    112, 128, 144, 160, 176, 192, 208, 224, 240, 256, 288, 320, 384,
  ]
  private static let sizes = [
    12: "xs", 14: "sm", 16: "base", 18: "lg", 20: "xl", 24: "2xl", 30: "3xl",
    36: "4xl", 48: "5xl", 60: "6xl", 72: "7xl", 96: "8xl", 128: "9xl",
  ]
  private static let radii = [
    0: "rounded-none", 4: "rounded", 6: "rounded-md", 8: "rounded-lg", 12: "rounded-xl",
    16: "rounded-2xl", 24: "rounded-3xl", 9999: "rounded-full",
  ]
  private static let keywords = [
    "display": [
      "flex": "flex", "inline-flex": "inline-flex", "grid": "grid",
      "inline-grid": "inline-grid", "block": "block", "inline-block": "inline-block",
      "none": "hidden",
    ],
    "flex-direction": [
      "row": "flex-row", "column": "flex-col", "row-reverse": "flex-row-reverse",
      "column-reverse": "flex-col-reverse",
    ],
    "flex-wrap": [
      "wrap": "flex-wrap", "nowrap": "flex-nowrap", "wrap-reverse": "flex-wrap-reverse",
    ],
    "flex": [
      "1": "flex-1", "1 1 0%": "flex-1", "none": "flex-none", "0 0 auto": "flex-none",
      "1 1 auto": "flex-auto",
    ],
    "justify-content": [
      "flex-start": "justify-start", "center": "justify-center", "flex-end": "justify-end",
      "space-between": "justify-between", "space-around": "justify-around",
      "space-evenly": "justify-evenly",
    ],
    "align-items": [
      "flex-start": "items-start", "flex-end": "items-end", "center": "items-center",
      "stretch": "items-stretch", "baseline": "items-baseline",
    ],
    "grid-auto-flow": [
      "row": "grid-flow-row", "column": "grid-flow-col", "dense": "grid-flow-dense",
    ],
    "text-align": [
      "left": "text-left", "center": "text-center", "right": "text-right",
      "justify": "text-justify",
    ],
    "line-height": [
      "1": "leading-none", "1.25": "leading-tight", "1.375": "leading-snug",
      "1.5": "leading-normal", "1.625": "leading-relaxed", "2": "leading-loose",
    ],
    "font-weight": [
      "100": "font-thin", "200": "font-extralight", "300": "font-light", "400": "font-normal",
      "normal": "font-normal", "500": "font-medium", "600": "font-semibold", "700": "font-bold",
      "bold": "font-bold", "800": "font-extrabold", "900": "font-black",
    ],
    "z-index": ["auto": "z-auto"],
  ]
  private static let colors = [
    "black": "black", "#000": "black", "#000000": "black", "rgb(0,0,0)": "black",
    "white": "white", "#fff": "white", "#ffffff": "white", "rgb(255,255,255)": "white",
    "transparent": "transparent", "rgba(0,0,0,0)": "transparent", "currentcolor": "current",
    "#3b82f6": "blue-500", "rgb(59,130,246)": "blue-500",
    "#ef4444": "red-500", "rgb(239,68,68)": "red-500",
    "#22c55e": "green-500", "rgb(34,197,94)": "green-500",
  ]

  static func utility(property: String, value: String) -> String {
    let declaration = InspectorDeclaration(name: property, value: value)
    let raw = declaration.plainValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = property.hasPrefix("--") ? property : property.lowercased()
    return (declaration.important ? "!" : "") + map(name, raw)
  }

  private static func map(_ name: String, _ raw: String) -> String {
    if let keyword = keywords[name]?[raw] { return keyword }
    let escaped = raw.replacingOccurrences(of: "_", with: #"\_"#)
      .split(whereSeparator: \.isWhitespace).joined(separator: "_")
    let fallback = "[\(name):\(escaped)]"
    let px = pixels(raw)
    if let prefix = spacing[name] {
      if raw == "auto", prefix.hasPrefix("m") { return prefix + "-auto" }
      if let px, steps.contains(abs(px)) || abs(px) == 1,
        px >= 0 || prefix.hasPrefix("m"),
        name != "line-height" || (12...40).contains(px)
      {
        let number = abs(px)
        let step = number == 1 ? "px" : "\(number / 4)" + (number % 4 == 0 ? "" : ".5")
        return (px < 0 ? "-" : "") + prefix + "-" + step
      }
      return "\(prefix)-[\(escaped)]"
    }
    switch name {
    case "font-size":
      if let px, let size = sizes[px] { return "text-" + size }
      return "text-[length:\(escaped)]"
    case "border-radius":
      return px.flatMap { radii[$0] } ?? "rounded-[\(escaped)]"
    case "color", "background-color", "border-color":
      let prefix = name == "color" ? "text" : (name == "background-color" ? "bg" : "border")
      let key = raw.lowercased().replacingOccurrences(of: " ", with: "")
      let color = colors[key] ?? (raw.hasPrefix("var(") ? "[color:\(escaped)]" : "[\(escaped)]")
      return prefix + "-" + color
    case "opacity":
      let percent = raw.hasSuffix("%")
      if let value = Double(percent ? String(raw.dropLast()) : raw),
        let step = Int(exactly: value * (percent ? 1 : 100)), (0...100).contains(step),
        step.isMultiple(of: 5)
      {
        return "opacity-\(step)"
      }
      return "opacity-[\(escaped)]"
    case "z-index":
      if let z = Int(raw), (-50...50).contains(z), z.isMultiple(of: 10) {
        return (z < 0 ? "-" : "") + "z-\(abs(z))"
      }
      return "z-[\(escaped)]"
    case "grid-template-columns", "grid-template-rows":
      let columns = name.hasSuffix("columns")
      let prefix = columns ? "grid-cols" : "grid-rows"
      let compact = raw.replacingOccurrences(of: " ", with: "")
      for count in 1...(columns ? 12 : 6) where compact == "repeat(\(count),minmax(0,1fr))" {
        return "\(prefix)-\(count)"
      }
      return "\(prefix)-[\(escaped)]"
    default: return fallback
    }
  }

  private static func pixels(_ value: String) -> Int? {
    if value == "0" { return 0 }
    let rem = value.hasSuffix("rem")
    guard rem || value.hasSuffix("px"),
      let number = Double(value.dropLast(rem ? 3 : 2)), abs(number) <= 10000
    else { return nil }
    return Int(exactly: number * (rem ? 16 : 1))
  }
}
