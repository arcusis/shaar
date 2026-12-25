// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The other side of the gate. It lies on the page only: the sidebar beside it is already the real
/// one, with the first new Space.
struct ImportGateArrival: View {
  let model: ImportGateModel
  let receipt: SidebarImportReceipt
  let pictures: GatePictures
  let window: CGSize
  /// The page in the window. In Hebrew its leading edge is the right one.
  let page: CGRect
  let onClose: () -> Void
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.gateText) private var text

  var body: some View {
    let ink = GateInk(isNight: colorScheme == .dark)
    let measures = ImportGateColumn.Measures(GateLayout(size: window))
    let card = RoundedRectangle(
      cornerRadius: BrowserChromeLayout.pageCardRadius, style: .continuous)
    ZStack(alignment: .topLeading) {
      GateScene(
        motion: GateMotion(walk: 1), stones: [], pictures: pictures, titleBarHeight: page.minY,
        sidebarWidth: page.minX
      )
      .frame(width: window.width, height: window.height)
      .offset(x: -page.minX, y: -page.minY)
      words(ink: ink, measures: measures)
        .frame(width: measures.isCompact ? 290 : 384, alignment: .leading)
        .padding(.leading, measures.isCompact ? 28 : 72)
        .padding(.top, max(24, measures.top - page.minY))
    }
    .frame(width: page.width, height: page.height, alignment: .topLeading)
    .clipShape(card).contentShape(card)
    .offset(x: page.minX, y: page.minY)
    .disabled(model.isWorking)
  }

  private func words(ink: GateInk, measures: ImportGateColumn.Measures) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      GateTitle(
        words: text.title(model.step, source: model.source, newSpaces: nil, front: ""),
        measures: measures, ink: ink)
      Text(text.arrived(receipt)).font(BrandFont.font(size: measures.textSize, weight: 400))
        .lineSpacing(4).foregroundStyle(ink.soft)
        .frame(minHeight: measures.textHeight, alignment: .topLeading)
        .padding(.top, measures.gap)
      HStack(spacing: measures.isCompact ? 4 : 8) {
        Button(text.string("Start Browsing"), action: onClose).keyboardShortcut(.defaultAction)
          .buttonStyle(GateButtonStyle(kind: .main, ink: ink, measures: measures))
        Button(text.string("Undo Import")) { Task { await model.undo() } }
          .buttonStyle(GateButtonStyle(kind: .quiet, ink: ink, measures: measures))
      }
      .padding(.top, measures.gap)
      VStack(alignment: .leading, spacing: 8) {
        if let notice = model.storageNotice { Text(notice) }
        if let words = text.roomForFavorites(receipt) { Text(words) }
        Text(text.string("A tab loads its page when you click it."))
      }
      .font(BrandFont.font(size: 13, weight: 400)).foregroundStyle(ink.deep)
      .frame(maxWidth: 252, alignment: .leading).padding(.top, 24)
    }
  }
}
