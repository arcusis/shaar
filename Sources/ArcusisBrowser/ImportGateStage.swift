// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import SwiftUI

/// The gate with its stones and the sidebar that stands in it. All of them follow one camera and
/// one clock, so they move together.
struct ImportGateStage: View, Animatable {
  let model: ImportGateModel
  let pictures: GatePictures
  let layout: GateLayout
  let page: CGRect
  let frames: ImportGateFrames
  /// `walk` is the time here. The pace of the steps comes on top of it.
  var motion: GateMotion

  nonisolated var animatableData: GateMotion.AnimatableData {
    get { motion.animatableData }
    set { motion.animatableData = newValue }
  }

  private var moment: GateMotion {
    GateMotion(
      walk: ImportGateWalk.pace(motion.walk), nearness: motion.nearness, light: motion.light)
  }

  var body: some View {
    let _ = frames.count(self.motion.walk)
    let motion = moment
    let walk = ImportGateWalk(layout: layout, page: page, motion: motion)
    let places = GateShape.stonePlaces(model.places.count)
    let picture = walk.picture
    ZStack(alignment: .topLeading) {
      GateScene(
        motion: motion, stones: places, pictures: pictures, titleBarHeight: layout.titleBarHeight,
        sidebarWidth: layout.sidebarWidth
      )
      .mask(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: picture.radius, style: .continuous)
          .frame(width: picture.frame.width, height: picture.frame.height)
          .offset(x: picture.frame.minX, y: picture.frame.minY)
      }
      content(walk, places: places)
    }
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder private func content(_ walk: ImportGateWalk, places: [CGPoint]) -> some View {
    if let front = model.front {
      let isCompact = layout.unit < 0.9
      let sidebar = walk.sidebar(
        height: ImportGateSidebar.height(
          of: front, favorites: model.frontFavorites.count, isCompact: isCompact))
      let stones = stones(walk, places: places, sidebar: sidebar)
      ImportGateSidebar(
        model: model, place: front, isCompact: isCompact && sidebar.docked < 0.5,
        landed: walk.motion.walk > 0 ? stones.filter(\.stone.hasLanded).count : nil
      )
      .frame(
        width: sidebar.frame.width / sidebar.zoom, height: sidebar.frame.height / sidebar.zoom
      )
      .clipShape(.rect(cornerRadius: 13 * (1 - sidebar.docked), style: .continuous))
      .shadow(
        color: Color(red: 0.16, green: 0.2, blue: 0.08).opacity(0.26 * (1 - sidebar.docked)),
        radius: 17, y: 10
      )
      .scaleEffect(sidebar.zoom)
      .position(x: sidebar.frame.midX, y: sidebar.frame.midY)
      .mask { crown(floating: sidebar.floating, walk.motion) }
      ForEach(stones, id: \.place.id) { stoneView($0.place, $0.stone) }
    } else if case .missing = model.step {
      dropPlace
    }
  }

  private func stoneView(_ place: ImportGateModel.Place, _ stone: ImportGateWalk.Stone)
    -> some View
  {
    ImportGateStone(place: place, isFront: place.id == model.frontID) {
      model.showPlace(place.id)
      model.startChoosing()
    }
    .onHover { if $0, model.step == .found { model.showPlace(place.id) } }
    .scaleEffect(stone.scale).opacity(stone.opacity).position(stone.center)
  }

  private func stones(
    _ walk: ImportGateWalk, places: [CGPoint], sidebar: ImportGateWalk.Sidebar
  ) -> [(place: ImportGateModel.Place, stone: ImportGateWalk.Stone)] {
    let coming = model.chosen.map(\.id)
    return zip(model.places, places).map { place, point in
      guard let number = coming.firstIndex(of: place.id) else {
        return (place, walk.stayingStone(at: point))
      }
      return (
        place, walk.stone(at: point, number: number, count: coming.count, sidebar: sidebar)
      )
    }
  }

  /// The crown of the gate cuts the upper corners of the sidebar, like any door behind it. It lets
  /// go of them as the sidebar comes out.
  @ViewBuilder private func crown(floating: Double, _ motion: GateMotion) -> some View {
    let camera = GateCamera(layout, motion)
    if floating < 1, camera.isInFront(of: GateShape.back) {
      let opening = GateShape.opening
      camera.filled(
        GateShape.Arch(
          radius: opening.radius + 1_600 * floating, rise: opening.rise, depth: opening.depth)
      )
      .flipsForRightToLeftLayoutDirection(true)
    } else {
      Rectangle()
    }
  }

  private var dropPlace: some View {
    let foot = GateCamera(layout, moment).point(0, 0, GateShape.back)
    return ImportGateDropPlace { url in Task { await model.readChosen(url) } }
      .frame(width: 184 * layout.unit, height: 240 * layout.unit)
      .position(x: foot.x, y: foot.y - 156 * layout.unit)
  }
}

/// A click or a key ends the walk.
struct ImportGateSkip: View {
  let action: () -> Void

  var body: some View {
    ZStack {
      Color.clear.contentShape(Rectangle()).onTapGesture(perform: action)
      Group {
        Button("", action: action).keyboardShortcut(.defaultAction)
        Button("", action: action).keyboardShortcut(.cancelAction)
      }
      .buttonStyle(.plain).frame(width: 0, height: 0).opacity(0)
    }
    .accessibilityHidden(true)
  }
}
