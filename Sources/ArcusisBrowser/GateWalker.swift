// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The figure of the brand landscapes, seen from behind. It is 100 units high.
struct GateWalker {
  enum Shadow { case besideTheFeet, towardsTheLight }

  let palette: GatePalette
  /// Where the legs are, in steps. 0 stands still.
  var stride = 0.0
  var opacity = 1.0
  var shadow = Shadow.besideTheFeet

  private var swing: Double { sin(stride * 2 * .pi) }
  private var lift: Double { stride == 0 ? 0 : abs(cos(stride * 2 * .pi)) * 2.4 }
  private var dark: Color { palette.pick(0x14302B, 0x071C19).color }
  private var coat: Color { palette.pick(0xDD532C, 0xA5442A).color }
  private var foldOfCoat: Color { palette.pick(0xBD4022, 0x823420).color }

  func draw(at feet: CGPoint, height: Double, in context: GraphicsContext) {
    var figure = context
    figure.opacity = opacity
    figure.translateBy(x: feet.x, y: feet.y)
    figure.scaleBy(x: height / 100, y: height / 100)
    drawShadow(in: figure)
    figure.translateBy(x: 0, y: -lift)
    for side in [-1.0, 1] { drawLeg(side, in: figure) }
    drawCoat(in: figure)
    for side in [-1.0, 1] { drawArm(side, in: figure) }
    figure.fill(circle(x: 0, y: -90, radius: 9.6), with: .color(dark))
  }

  private func drawShadow(in context: GraphicsContext) {
    var path = Path()
    switch shadow {
    case .besideTheFeet:
      path.addEllipse(in: CGRect(x: -52, y: -3.6, width: 64, height: 7.2))
    case .towardsTheLight:
      path.addLines([CGPoint(x: -9, y: 0), CGPoint(x: 9, y: 0), CGPoint(x: 17, y: -44)])
      path.addQuadCurve(to: CGPoint(x: 6, y: -44), control: CGPoint(x: 12, y: -58))
    }
    let color =
      palette.isNight ? GateColor(0x021211).opacity(0.5) : GateColor(0x143A2E).opacity(0.42)
    context.fill(path, with: .color(color))
  }

  private func drawLeg(_ side: Double, in context: GraphicsContext) {
    let raised = max(0, side * swing) * 9
    var leg = Path()
    leg.addLines([
      CGPoint(x: side * 1.5, y: -34), CGPoint(x: side * 10, y: -34),
      CGPoint(x: side * 7.4, y: -2 - raised), CGPoint(x: side * 11, y: lift - raised),
      CGPoint(x: side * 2, y: lift - raised),
    ])
    context.fill(leg, with: .color(dark))
  }

  private func drawCoat(in context: GraphicsContext) {
    var body = Path()
    body.move(to: CGPoint(x: -10, y: -79))
    body.addQuadCurve(to: CGPoint(x: 10, y: -79), control: CGPoint(x: 0, y: -84))
    body.addLine(to: CGPoint(x: 14, y: -31))
    body.addQuadCurve(to: CGPoint(x: -14, y: -31), control: CGPoint(x: 0, y: -28))
    context.fill(body, with: .color(coat))
    var fold = Path()
    fold.addLines([
      CGPoint(x: 3, y: -81), CGPoint(x: 10, y: -79), CGPoint(x: 14, y: -31),
      CGPoint(x: 6, y: -29.5),
    ])
    context.fill(fold, with: .color(foldOfCoat))
  }

  private func drawArm(_ side: Double, in context: GraphicsContext) {
    var arm = context
    arm.translateBy(x: side * 11, y: -76)
    arm.rotate(by: .radians(side * -0.1 + side * swing * 0.22))
    let sleeve = Path(
      roundedRect: CGRect(x: -3.6, y: 0, width: 7.2, height: 33), cornerRadius: 3.5)
    arm.fill(sleeve, with: .color(side < 0 ? coat : foldOfCoat))
    arm.fill(circle(x: 0, y: 35, radius: 3), with: .color(dark))
  }

  private func circle(x: Double, y: Double, radius: Double) -> Path {
    Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
  }
}
