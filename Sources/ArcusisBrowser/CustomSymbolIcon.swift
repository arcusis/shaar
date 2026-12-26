// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Custom SF-Symbol-matched vector icons drawn on a normalized 24×24 coordinate space.
/// All icons inherit `.foregroundStyle(...)` and scale with the surrounding `.font(...)`.
enum CustomSymbolIcon: String, CaseIterable, Sendable {
  case starOfDavid = "shaar.star.of.david"
  case synagogue = "shaar.synagogue"
  case menorah = "shaar.menorah"
  case torah = "shaar.torah"
  case church = "shaar.church"
  case cross = "shaar.cross"
  case orthodoxCross = "shaar.cross.orthodox"
  case mosque = "shaar.mosque"
  case crescent = "shaar.crescent"
  case dove = "shaar.dove"
  case israelFlag = "shaar.flag.israel"

  var accessibilityLabel: String {
    switch self {
    case .starOfDavid: SettingsL10n.string("Star of David")
    case .synagogue: SettingsL10n.string("Synagogue")
    case .menorah: SettingsL10n.string("Menorah")
    case .torah: SettingsL10n.string("Torah Scroll")
    case .church: SettingsL10n.string("Church")
    case .cross: SettingsL10n.string("Cross")
    case .orthodoxCross: SettingsL10n.string("Orthodox Cross")
    case .mosque: SettingsL10n.string("Mosque")
    case .crescent: SettingsL10n.string("Star and Crescent")
    case .dove: SettingsL10n.string("Peace Dove")
    case .israelFlag: SettingsL10n.string("Israeli Flag")
    }
  }

  var searchKeywords: String {
    switch self {
    case .starOfDavid:
      "star of david magen david judaism jewish israel faith religion מגן דוד כוכב יהדות יהודי ישראל דת אמונה"
    case .synagogue:
      "synagogue shul temple judaism jewish faith religion building בית כנסת יהדות תפילה מקדש דת אמונה"
    case .menorah:
      "menorah hanukkah chanukah judaism jewish faith religion מנורה חנוכה חנוכייה יהדות דת אמונה"
    case .torah:
      "torah scroll bible judaism jewish faith religion ספר תורה מגילה תנ״ך יהדות דת אמונה"
    case .church:
      "church chapel cathedral christian christianity faith religion building כנסייה כנסיה קתדרלה נצרות נוצרי דת אמונה"
    case .cross:
      "cross christian christianity faith religion צלב נצרות נוצרי דת אמונה"
    case .orthodoxCross:
      "orthodox cross christian christianity faith religion צלב אורתודוקסי נצרות נוצרי דת אמונה"
    case .mosque:
      "mosque islam muslim faith religion building מסגד אסלאם איסלאם מוסלמי תפילה דת אמונה"
    case .crescent:
      "star and crescent islam muslim faith religion כוכב וסהר ירח אסלאם איסלאם מוסלמי דת אמונה"
    case .dove:
      "peace dove bird faith religion יונת שלום יונה ציפור דת אמונה"
    case .israelFlag:
      "israel israeli flag magen david jerusalem tel aviv hasbara דגל ישראל ישראלי מגן דוד ירושלים תל אביב"
    }
  }

  /// Renders the icon into a template `NSImage` for AppKit surfaces such as native menus.
  func templateNSImage(pointSize: CGFloat = 15) -> NSImage {
    let size = NSSize(width: pointSize, height: pointSize)
    let image = NSImage(size: size, flipped: true) { rect in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      let path = self.cgPath(in: rect)
      context.setStrokeColor(NSColor.labelColor.cgColor)
      context.setFillColor(NSColor.labelColor.cgColor)
      context.setLineCap(.round)
      context.setLineJoin(.round)
      context.setLineWidth(self.strokeWidth(for: rect))
      context.addPath(path)
      context.strokePath()
      if let fillPath = self.fillCGPath(in: rect) {
        context.addPath(fillPath)
        context.fillPath()
      }
      return true
    }
    image.isTemplate = true
    return image
  }

  func strokeWidth(for rect: CGRect) -> CGFloat {
    let unit = min(rect.width, rect.height) / 24.0
    switch self {
    case .israelFlag:
      return max(0.85, unit * 1.25)
    case .starOfDavid, .cross, .orthodoxCross, .menorah:
      return max(1.0, unit * 1.65)
    default:
      return max(0.95, unit * 1.5)
    }
  }

  func path(in rect: CGRect) -> Path {
    Path(cgPath(in: rect))
  }

  func fillPath(in rect: CGRect) -> Path? {
    fillCGPath(in: rect).map(Path.init)
  }

  private func cgPath(in rect: CGRect) -> CGPath {
    let side = min(rect.width, rect.height)
    let ox = rect.midX - side / 2
    let oy = rect.midY - side / 2
    let s = side / 24.0
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: ox + x * s, y: oy + y * s)
    }

    let path = CGMutablePath()

    switch self {
    case .starOfDavid:
      addStarOfDavid(to: path, center: pt(12, 12), radius: 9.2 * s)

    case .synagogue:
      // Stepped base line
      path.move(to: pt(2.5, 21))
      path.addLine(to: pt(21.5, 21))
      // Main building walls
      path.move(to: pt(4.5, 21))
      path.addLine(to: pt(4.5, 11.5))
      path.addLine(to: pt(19.5, 11.5))
      path.addLine(to: pt(19.5, 21))
      // Central dome rising above cornice
      path.move(to: pt(6.5, 11.5))
      path.addCurve(to: pt(17.5, 11.5), control1: pt(6.5, 4.8), control2: pt(17.5, 4.8))
      // Small finial & Star hint above dome
      path.move(to: pt(12, 6.4))
      path.addLine(to: pt(12, 3.2))
      path.move(to: pt(10.3, 4.6))
      path.addLine(to: pt(13.7, 4.6))
      // Arched central entrance
      path.move(to: pt(9.5, 21))
      path.addLine(to: pt(9.5, 16.5))
      path.addCurve(to: pt(14.5, 16.5), control1: pt(9.5, 13.8), control2: pt(14.5, 13.8))
      path.addLine(to: pt(14.5, 21))
      // Side arched windows
      path.move(to: pt(7, 15.2))
      path.addLine(to: pt(7, 17.5))
      path.move(to: pt(17, 15.2))
      path.addLine(to: pt(17, 17.5))

    case .menorah:
      // Central stem
      path.move(to: pt(12, 4.5))
      path.addLine(to: pt(12, 20.5))
      // Base
      path.move(to: pt(7.5, 20.5))
      path.addLine(to: pt(16.5, 20.5))
      // 3 concentric U-shaped branches (7 total tips)
      for (dx, bottomY) in [(3.0, 11.8), (6.0, 14.3), (9.0, 16.8)] as [(CGFloat, CGFloat)] {
        path.move(to: pt(12 - dx, 6.0))
        path.addLine(to: pt(12 - dx, bottomY - dx * 0.45))
        path.addArc(
          center: pt(12, bottomY - dx * 0.45),
          radius: dx * s,
          startAngle: .pi,
          endAngle: 0,
          clockwise: true)
        path.addLine(to: pt(12 + dx, 6.0))
      }

    case .torah:
      // Left wooden roller + handles
      path.move(to: pt(6.5, 3))
      path.addLine(to: pt(6.5, 21))
      path.move(to: pt(5, 3.5))
      path.addLine(to: pt(8, 3.5))
      path.move(to: pt(5, 20.5))
      path.addLine(to: pt(8, 20.5))
      // Right wooden roller + handles
      path.move(to: pt(17.5, 3))
      path.addLine(to: pt(17.5, 21))
      path.move(to: pt(16, 3.5))
      path.addLine(to: pt(19, 3.5))
      path.move(to: pt(16, 20.5))
      path.addLine(to: pt(19, 20.5))
      // Parchment top & bottom edges
      path.move(to: pt(6.5, 6.2))
      path.addLine(to: pt(17.5, 6.2))
      path.move(to: pt(6.5, 17.8))
      path.addLine(to: pt(17.5, 17.8))
      // Script lines
      path.move(to: pt(9.3, 9.8))
      path.addLine(to: pt(14.7, 9.8))
      path.move(to: pt(9.3, 12.2))
      path.addLine(to: pt(14.7, 12.2))
      path.move(to: pt(9.3, 14.6))
      path.addLine(to: pt(13.2, 14.6))

    case .church:
      // Cross at top of steeple
      path.move(to: pt(12, 2.5))
      path.addLine(to: pt(12, 7.2))
      path.move(to: pt(10, 4.4))
      path.addLine(to: pt(14, 4.4))
      // Pitched roof
      path.move(to: pt(3.5, 13))
      path.addLine(to: pt(12, 7.2))
      path.addLine(to: pt(20.5, 13))
      // Walls & base
      path.move(to: pt(5, 12))
      path.addLine(to: pt(5, 21))
      path.addLine(to: pt(19, 21))
      path.addLine(to: pt(19, 12))
      // Arched door
      path.move(to: pt(9.7, 21))
      path.addLine(to: pt(9.7, 16.5))
      path.addCurve(to: pt(14.3, 16.5), control1: pt(9.7, 14), control2: pt(14.3, 14))
      path.addLine(to: pt(14.3, 21))

    case .cross:
      // Latin cross
      path.move(to: pt(12, 3))
      path.addLine(to: pt(12, 21))
      path.move(to: pt(6, 8.8))
      path.addLine(to: pt(18, 8.8))

    case .orthodoxCross:
      // Vertical beam
      path.move(to: pt(12, 2.8))
      path.addLine(to: pt(12, 21.2))
      // Top bar
      path.move(to: pt(9, 5.8))
      path.addLine(to: pt(15, 5.8))
      // Main crossbar
      path.move(to: pt(5.8, 9.6))
      path.addLine(to: pt(18.2, 9.6))
      // Slanted bottom bar
      path.move(to: pt(8.5, 17.6))
      path.addLine(to: pt(15.5, 15.2))

    case .mosque:
      // Base line
      path.move(to: pt(2.5, 21))
      path.addLine(to: pt(21.5, 21))
      // Twin minarets
      path.move(to: pt(4.5, 21))
      path.addLine(to: pt(4.5, 9.5))
      path.addLine(to: pt(5.8, 7.2))
      path.addLine(to: pt(7.1, 9.5))
      path.addLine(to: pt(7.1, 21))
      path.move(to: pt(16.9, 21))
      path.addLine(to: pt(16.9, 9.5))
      path.addLine(to: pt(18.2, 7.2))
      path.addLine(to: pt(19.5, 9.5))
      path.addLine(to: pt(19.5, 21))
      // Central onion dome
      path.move(to: pt(7.1, 13))
      path.addCurve(to: pt(12, 5.2), control1: pt(6.5, 9.2), control2: pt(10, 7.2))
      path.addCurve(to: pt(16.9, 13), control1: pt(14, 7.2), control2: pt(17.5, 9.2))
      // Finial
      path.move(to: pt(12, 5.2))
      path.addLine(to: pt(12, 3.2))
      // Arched entrance
      path.move(to: pt(10, 21))
      path.addLine(to: pt(10, 17))
      path.addCurve(to: pt(14, 17), control1: pt(10, 14.8), control2: pt(14, 14.8))
      path.addLine(to: pt(14, 21))

    case .crescent:
      // Crescent moon
      path.move(to: pt(14.8, 5.2))
      path.addCurve(to: pt(14.8, 18.8), control1: pt(5.2, 4.8), control2: pt(5.2, 19.2))
      path.addCurve(to: pt(14.8, 5.2), control1: pt(9.6, 17.2), control2: pt(9.6, 6.8))
      path.closeSubpath()
      // 5-pointed star to the right
      addFivePointStar(to: path, center: pt(17.2, 12), outerRadius: 3.1 * s, innerRadius: 1.3 * s)

    case .dove:
      // Stylized peace dove in flight
      path.move(to: pt(4, 15.5))
      path.addCurve(to: pt(13.5, 16.2), control1: pt(7, 17.5), control2: pt(11, 17.5))
      path.addCurve(to: pt(19.5, 10.5), control1: pt(16.5, 15), control2: pt(18.5, 12.8))
      path.addCurve(to: pt(15.2, 8.2), control1: pt(19.5, 8.2), control2: pt(17, 7.4))
      path.addCurve(to: pt(8.5, 5.5), control1: pt(13.5, 6.5), control2: pt(11.2, 5.2))
      path.addCurve(to: pt(9.2, 12.2), control1: pt(7.2, 8.5), control2: pt(7.8, 10.8))
      path.addLine(to: pt(4, 15.5))
      // Beak / olive twig hint
      path.move(to: pt(19.5, 10.5))
      path.addLine(to: pt(21.4, 9.8))

    case .israelFlag:
      // Outer rounded flag border (20×14 centered in 24×24)
      let flagRect = CGRect(x: ox + 2.0 * s, y: oy + 5.0 * s, width: 20.0 * s, height: 14.0 * s)
      path.addRoundedRect(in: flagRect, cornerWidth: 2.0 * s, cornerHeight: 2.0 * s)
      // Top & bottom horizontal stripes
      path.move(to: pt(2.4, 7.8))
      path.addLine(to: pt(21.6, 7.8))
      path.move(to: pt(2.4, 16.2))
      path.addLine(to: pt(21.6, 16.2))
      // Centered Star of David
      addStarOfDavid(to: path, center: pt(12, 12), radius: 3.15 * s)
    }

    return path
  }

  private func fillCGPath(in rect: CGRect) -> CGPath? {
    nil
  }

  private func addStarOfDavid(to path: CGMutablePath, center: CGPoint, radius: CGFloat) {
    // Upward equilateral triangle
    for index in 0..<3 {
      let angle = -CGFloat.pi / 2 + CGFloat(index) * (2 * .pi / 3)
      let p = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
      if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    path.closeSubpath()
    // Downward equilateral triangle
    for index in 0..<3 {
      let angle = CGFloat.pi / 2 + CGFloat(index) * (2 * .pi / 3)
      let p = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
      if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    path.closeSubpath()
  }

  private func addFivePointStar(
    to path: CGMutablePath, center: CGPoint, outerRadius: CGFloat, innerRadius: CGFloat
  ) {
    for index in 0..<10 {
      let radius = index.isMultiple(of: 2) ? outerRadius : innerRadius
      let angle = -CGFloat.pi / 2 + CGFloat(index) * (.pi / 5)
      let p = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
      if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    path.closeSubpath()
  }
}

/// SwiftUI view that renders a `CustomSymbolIcon` at the exact optical size of an SF Symbol
/// by sizing against a hidden SF Symbol baseline reference.
struct CustomSymbolIconView: View {
  let icon: CustomSymbolIcon

  var body: some View {
    Image(systemName: "square")
      .opacity(0)
      .overlay {
        GeometryReader { proxy in
          let rect = CGRect(origin: .zero, size: proxy.size)
          icon.path(in: rect)
            .stroke(
              style: StrokeStyle(
                lineWidth: icon.strokeWidth(for: rect),
                lineCap: .round,
                lineJoin: .round))
        }
        .scaleEffect(1.12)
      }
      .accessibilityLabel(icon.accessibilityLabel)
  }
}
