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

  private var onTheirWay: some View {
    HStack(spacing: 6) {
      ProgressView().controlSize(.mini)
      Text(
        text.string(model.isWorking ? "Stopping the import…" : "Adding your bookmarks and history…")
      )
    }
  }

  /// What did not go as expected, on a surface of its own, so that nobody misses it.
  private var hasNews: Bool {
    failed != nil || !remarks.isEmpty
  }

  private var failed: String? {
    model.isDelivering ? nil : model.delivery.flatMap(text.failed)
  }

  private var remarks: [String] {
    [
      model.storageNotice, model.delivery.flatMap { text.withoutRoom($0, from: model.source) },
      text.roomForFavorites(receipt),
    ].compactMap(\.self)
  }

  private func news(ink: GateInk, measures: ImportGateColumn.Measures) -> some View {
    GateList(ink: ink) {
      if let failed {
        remark(failed)
        Button(action: model.deliverWhatIsMissing) {
          GateRow(title: text.string("Try Again"), height: measures.rowHeight, ink: ink) {
            Image(systemName: "arrow.clockwise").foregroundStyle(ink.action)
          }
        }
        .buttonStyle(GateRowStyle(ink: ink))
      }
      ForEach(remarks, id: \.self, content: remark)
    }
    .padding(.horizontal, 16).padding(.leading, -16)
  }

  private func remark(_ words: String) -> some View {
    Text(words).font(BrandFont.font(size: 13, weight: 400)).lineSpacing(3)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 16).padding(.vertical, 10)
  }

  private func words(ink: GateInk, measures: ImportGateColumn.Measures) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      GateTitle(
        words: text.title(model.step, source: model.source, newSpaces: nil, front: ""),
        measures: measures, ink: ink)
      Text(
        text.arrived(receipt, delivery: model.delivery, areProfiles: model.source != .arc)
      ).font(BrandFont.font(size: measures.textSize, weight: 400))
        .lineSpacing(4).foregroundStyle(ink.soft)
        .frame(minHeight: measures.textHeight, alignment: .topLeading)
        .padding(.top, measures.gap)
      HStack(spacing: measures.isCompact ? 4 : 8) {
        Button(text.string("Start Browsing"), action: onClose).keyboardShortcut(.defaultAction)
          .buttonStyle(GateButtonStyle(kind: .main, ink: ink, measures: measures))
        if !receipt.isEmpty || model.isDelivering || (model.delivery?.bookmarks ?? 0) > 0 {
          Button(text.string("Undo Import")) { Task { await model.undo() } }
            .buttonStyle(GateButtonStyle(kind: .quiet, ink: ink, measures: measures))
        }
      }
      .padding(.top, measures.gap)
      if hasNews {
        news(ink: ink, measures: measures).padding(.top, measures.isCompact ? 14 : 24)
      } else {
        VStack(alignment: .leading, spacing: 8) {
          if model.isDelivering { onTheirWay }
          Text(
            text.string(
              model.source == .arc
                ? "A tab loads its page when you click it."
                : "Bookmarks and history are in the Library, at the bottom of the sidebar."))
        }
        .font(BrandFont.font(size: 13, weight: 400)).foregroundStyle(ink.deep)
        .frame(maxWidth: 252, alignment: .leading).padding(.top, 24)
      }
    }
  }
}
