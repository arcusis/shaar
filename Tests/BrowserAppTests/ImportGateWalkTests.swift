// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI
import Testing

@testable import ArcusisBrowser
@testable import BrowserCore

struct ImportGateWalkTests {
  private static let window = CGSize(width: 1200, height: 760)
  private static let page = CGRect(x: 208, y: 40, width: 984, height: 712)
  private let layout = GateLayout(size: window, titleBarHeight: 40, sidebarWidth: 208)

  private func walk(_ value: Double) -> ImportGateWalk {
    ImportGateWalk(layout: layout, page: Self.page, motion: GateMotion(walk: value))
  }

  @Test func theSidebarStandsInTheGateAndEndsAtItsPlace() {
    let start = walk(0).sidebar(height: 362)
    let camera = GateCamera(layout, GateMotion())
    #expect(abs(start.frame.midX - camera.point(0, 0, GateShape.back).x) < 0.01)
    #expect(abs(start.frame.maxY - camera.point(0, 0, GateShape.back).y) < 0.01)
    #expect(start.docked == 0)
    let end = walk(1).sidebar(height: 362)
    #expect(end.docked == 1 && end.zoom == 1)
    #expect(end.frame == CGRect(x: 0, y: 32, width: 200, height: 728))
  }

  @Test func thePictureClosesAroundThePage() {
    #expect(walk(0).picture.frame == CGRect(origin: .zero, size: Self.window))
    #expect(walk(0.7).picture.radius == 0)
    #expect(walk(1).picture.frame == Self.page)
    #expect(abs(walk(1).picture.radius - BrowserChromeLayout.pageCardRadius) < 0.001)
  }

  @Test func everyStoneFliesToItsDot() {
    let places = GateShape.stonePlaces(12)
    for (number, place) in places.enumerated() {
      let sidebar = walk(0).sidebar(height: 300)
      let before = walk(0).stone(at: place, number: number, count: 12, sidebar: sidebar)
      let camera = GateCamera(layout, GateMotion())
      #expect(before.center == camera.point(place.x, place.y, 0))
      #expect(before.opacity == 1 && !before.hasLanded)
      let after = walk(0.7).stone(
        at: place, number: number, count: 12, sidebar: walk(0.7).sidebar(height: 300))
      #expect(after.hasLanded && after.opacity < 0.001)
      let foot = walk(0.7).sidebar(height: 300).frame
      #expect(foot.insetBy(dx: -1, dy: -1).contains(after.center))
    }
    let alone = walk(0.45).stone(
      at: places[0], number: 0, count: 1, sidebar: walk(0.45).sidebar(height: 300))
    #expect(alone.hasLanded)
  }

  @Test(arguments: [
    CGSize(width: 1200, height: 760), CGSize(width: 760, height: 520),
    CGSize(width: 1512, height: 900), CGSize(width: 900, height: 1300),
  ])
  func theSidebarNeverHidesThePerson(_ size: CGSize) {
    let layout = GateLayout(size: size, titleBarHeight: 40, sidebarWidth: 208)
    let page = CGRect(x: 208, y: 40, width: size.width - 216, height: size.height - 48)
    for step in 0...100 {
      let motion = GateMotion(walk: Double(step) / 100)
      let sidebar = ImportGateWalk(layout: layout, page: page, motion: motion).sidebar(height: 362)
      let scene = GateScenePainter(
        layout: layout, motion: motion, stones: [], palette: GatePalette(isNight: false),
        grain: GateGrain(tile: nil, pixelsPerPoint: 1), before: nil, beyond: nil)
      let people = [scene.person, motion.walk > 0.45 ? scene.arrivedPerson : nil]
      for person in people.compactMap(\.self) where person.opacity > 0.2 {
        let body = CGRect(
          x: person.feet.x - person.height * 0.15, y: person.feet.y - person.height,
          width: person.height * 0.3, height: person.height)
        #expect(!sidebar.frame.intersects(body), "Hidden at \(motion.walk) in \(size)")
      }
    }
  }

  @MainActor @Test func theWalkCountsItsPictures() throws {
    let frames = ImportGateFrames()
    #expect(frames.result == nil)
    let start = ContinuousClock.now
    for (walk, time) in [(0, 0), (0.2, 10), (0.2, 14), (0.4, 20), (0.6, 60), (1, 70)] {
      frames.count(walk, at: start + .milliseconds(time))
    }
    let result = try #require(frames.result)
    #expect(result.frames == 3 && result.gaps.first == .init(length: .milliseconds(40), place: 0.4))
    #expect(result.gaps.count == 2)
    #expect(abs(result.perSecond - 40) < 0.001)
    frames.report()
    #expect(frames.result == nil)
    frames.report()
  }

  @Test func whatStaysBehindGoesOut() {
    let place = GateShape.stonePlaces(3)[0]
    #expect(walk(0).stayingStone(at: place).opacity == 1)
    #expect(walk(0.3).stayingStone(at: place).opacity == 0)
    #expect(walk(1).stayingStone(at: place).opacity == 0)
  }

  @Test func thePaceStartsAndEndsWithTheClock() {
    #expect(ImportGateWalk.pace(0) == 0 && ImportGateWalk.pace(1) == 1)
    #expect(ImportGateWalk.pace(0.1) < 0.1 && ImportGateWalk.pace(0.9) > 0.9)
    #expect(ImportGateWalk.duration < 4)
  }

  @MainActor @Test func theImportIsDoneBeforeTheWalkAndASkipEndsIt() throws {
    let model = try ImportGateExample.model()
    model.arrive()
    #expect(model.step == .start)
    model.show(ImportGateExample.sidebar)
    model.updateFront { $0.isChosen = false }
    model.bringOver(withWalk: true)
    guard case .walking(let receipt) = model.step else {
      Issue.record("The walk did not start")
      return
    }
    #expect(model.actions.workspace.workspace.catalog.spaces.last?.name == "Clients")
    #expect(model.front?.id == "clients")
    model.goBack()
    model.turn(by: 1)
    #expect(model.step == .walking(receipt) && model.front?.id == "clients")
    model.arrive()
    #expect(model.step == .arrived(receipt))
  }

  @MainActor @Test(arguments: [0.1, 0.25, 0.4, 0.5, 0.65, 0.8, 0.9, 1])
  func everyMomentOfTheWalkIsDrawn(_ time: Double) throws {
    let model = try ImportGateExample.model()
    model.show(ImportGateExample.sidebar)
    model.bringOver(withWalk: true)
    let capture = ProcessInfo.processInfo.environment["SHAAR_GATE_CAPTURE"]
    let folder = capture.map { URL(filePath: $0) } ?? FileManager.default.temporaryDirectory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "walk-\(time).png")
    defer { if capture == nil { try? FileManager.default.removeItem(at: file) } }
    let stage = ImportGateStage(
      model: model, pictures: GatePictures(), layout: layout, page: Self.page,
      frames: ImportGateFrames(), motion: GateMotion(walk: time)
    )
    .environment(\.gateText, ImportGateText(language: .english))
    .frame(width: Self.window.width, height: Self.window.height)
    let picture = try VisualCapture.renderOffscreen(
      stage, size: Self.window, appearance: .aqua, to: file)
    #expect(picture.size == Self.window)
  }
}
