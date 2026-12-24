// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import SwiftUI
  import Testing

  @testable import ArcusisBrowser

  @Suite @MainActor struct AgentPointersTests {
    private let defaults = UserDefaults(suiteName: "AgentPointersTests-\(UUID())")!
    private let tab = UUID()
    private let page = CGSize(width: 800, height: 600)

    private func pointers() -> AgentPointers {
      let pointers = AgentPointers(defaults: defaults)
      pointers.measure(tab, page)
      return pointers
    }

    @Test func everyAgentHasItsOwnPointer() {
      let pointers = pointers()
      pointers.move("one", in: tab, to: CGPoint(x: 1, y: 2), isClick: false)
      pointers.move("two", in: tab, to: CGPoint(x: 3, y: 4), isClick: true)
      pointers.move("one", in: tab, to: CGPoint(x: 5, y: 6), isClick: true)
      let shown = pointers.pointers[tab] ?? []
      #expect(shown.map(\.id) == ["one", "two"])
      #expect(shown.map(\.point) == [CGPoint(x: 5, y: 6), CGPoint(x: 3, y: 4)])
      #expect(shown.map(\.clicks) == [1, 1])
    }

    @Test func anAgentHasItsOwnShadeInEveryTab() {
      let (pointers, other) = (pointers(), UUID())
      pointers.measure(other, page)
      for agent in ["one", "two"] { pointers.move(agent, in: tab, to: .zero, isClick: false) }
      pointers.move("two", in: other, to: .zero, isClick: false)
      #expect(pointers.pointers[tab]?.map(\.shade) == [0, 1])
      #expect(pointers.pointers[other]?.map(\.shade) == [1])
    }

    @Test func aTabThatWasTakenBackGetsNoPointer() {
      let pointers = pointers()
      pointers.move("one", in: tab, to: .zero, isClick: false)
      pointers.forget(tab)
      pointers.move("one", in: tab, to: .zero, isClick: false)
      #expect(pointers.pointers.isEmpty && pointers.pages.isEmpty)
    }

    @Test func theSwitchTakesAllAwayAndIsRemembered() {
      let pointers = pointers()
      #expect(pointers.isOn)
      pointers.move("one", in: tab, to: .zero, isClick: false)
      pointers.isOn = false
      #expect(pointers.pointers.isEmpty)
      #expect(!AgentPointers(defaults: defaults).isOn)
    }

    /// A page that is zoomed in has fewer points of its own than the view it fills.
    @Test func thePointIsWhereThePageHasIt() {
      let point = CGPoint(x: 200, y: 150)
      let zoomed = AgentPointerLayer.place(
        of: point, on: CGSize(width: 400, height: 300), in: page)
      #expect(zoomed == CGPoint(x: 400, y: 300))
      #expect(AgentPointerLayer.place(of: point, on: page, in: page) == point)
    }

    /// Drawn without a window. The view is twice as large as the page has points.
    @Test func eachAgentIsDrawnInItsShadeWhereItWorks() throws {
      let (pointers, other) = (pointers(), UUID())
      pointers.measure(other, page)
      pointers.move("one", in: tab, to: CGPoint(x: 100, y: 50), isClick: true)
      pointers.move("two", in: tab, to: CGPoint(x: 100, y: 200), isClick: false)
      pointers.move("three", in: other, to: CGPoint(x: 100, y: 350), isClick: false)
      let layer = AgentPointerLayer(tabID: tab, pointers: pointers).frame(
        width: 1_600, height: 1_200)
      let picture = try NSBitmapImageRep(cgImage: #require(ImageRenderer(content: layer).cgImage))
      for (shade, y) in [(0, 100), (1, 400)] {
        let color = AgentPointerShade.all[shade]
        #expect(isColor(color, in: picture, x: 208, y: y + 10), "The arrow of agent \(shade)")
        let name = color.mix(with: .black, by: AgentPointerName.darkness, in: .device)
        #expect(isColor(name, in: picture, x: 225, y: y + 32), "The name of agent \(shade)")
        #expect(picture.colorAt(x: 190, y: y)?.alphaComponent == 0)
      }
      #expect(picture.colorAt(x: 208, y: 710)?.alphaComponent == 0, "It works in another tab")
    }

    private func isColor(_ color: Color, in picture: NSBitmapImageRep, x: Int, y: Int) -> Bool {
      guard let seen = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
        let wanted = NSColor(color).usingColorSpace(.sRGB)
      else { return false }
      return seen.alphaComponent > 0.99
        && [\.redComponent, \.greenComponent, \.blueComponent].allSatisfy {
          (part: KeyPath<NSColor, CGFloat>) in
          abs(seen[keyPath: part] - wanted[keyPath: part]) < 0.12
        }
    }

    @Test(arguments: [
      (CGPoint(x: 400, y: 300), true, true), (CGPoint(x: 750, y: 300), false, true),
      (CGPoint(x: 400, y: 580), true, false), (CGPoint(x: 790, y: 590), false, false),
    ]) func theNameIsNotCutOff(place: CGPoint, isRight: Bool, isBelow: Bool) {
      let name = CGSize(width: 90, height: 22)
      let corner = AgentPointerName.corner(of: name, at: place, on: page)
      #expect((corner.x > 0) == isRight && (corner.y > 0) == isBelow)
      let box = CGRect(origin: place, size: name).offsetBy(dx: corner.x, dy: corner.y)
      #expect(CGRect(origin: .zero, size: page).contains(box))
    }
  }
#endif
