// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Which edges of a scrolling list still have content past them.
struct SidebarScrollEdges: Equatable {
  static let tolerance: CGFloat = 1

  private(set) var hasContentAbove = false
  private(set) var hasContentBelow = false

  init() {}

  init(contentOffset: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat) {
    hasContentAbove = contentOffset > Self.tolerance
    hasContentBelow = contentHeight - viewportHeight - contentOffset > Self.tolerance
  }

  init(_ geometry: ScrollGeometry) {
    self.init(
      contentOffset: geometry.contentOffset.y + geometry.contentInsets.top,
      contentHeight: geometry.contentSize.height,
      viewportHeight: geometry.containerSize.height - geometry.contentInsets.top
        - geometry.contentInsets.bottom)
  }
}

/// Hides the scroll bar and softly fades the edges that have more content past them.
/// The mask never takes hits, so wheel, keyboard, accessibility and drag autoscroll are untouched.
private struct SidebarScrollFade: ViewModifier {
  static let fadeHeight: CGFloat = 20
  static let fadeAnimation = Animation.easeOut(duration: 0.15)

  let showsFade: Bool
  let reduceMotion: Bool
  @State private var edges = SidebarScrollEdges()

  private var visibleEdges: SidebarScrollEdges { showsFade ? edges : SidebarScrollEdges() }

  func body(content: Content) -> some View {
    content
      .scrollIndicators(.never)
      .onScrollGeometryChange(for: SidebarScrollEdges.self) {
        SidebarScrollEdges($0)
      } action: {
        _, new in
        edges = new
      }
      .mask {
        SidebarScrollFadeMask(edges: visibleEdges)
          .animation(reduceMotion ? nil : Self.fadeAnimation, value: visibleEdges)
      }
  }
}

private struct SidebarScrollFadeMask: View {
  let edges: SidebarScrollEdges

  var body: some View {
    Rectangle()
      .fill(.black)
      .overlay(alignment: .top) { fade(from: .top, visible: edges.hasContentAbove) }
      .overlay(alignment: .bottom) { fade(from: .bottom, visible: edges.hasContentBelow) }
      .compositingGroup()
  }

  private func fade(from edge: UnitPoint, visible: Bool) -> some View {
    let inward = edge == .top ? UnitPoint.bottom : .top
    return LinearGradient(colors: [.black, .clear], startPoint: edge, endPoint: inward)
      .frame(height: SidebarScrollFade.fadeHeight)
      .opacity(visible ? 1 : 0)
      .blendMode(.destinationOut)
  }
}

extension View {
  func sidebarScrollFade(showsFade: Bool, reduceMotion: Bool) -> some View {
    modifier(SidebarScrollFade(showsFade: showsFade, reduceMotion: reduceMotion))
  }
}
