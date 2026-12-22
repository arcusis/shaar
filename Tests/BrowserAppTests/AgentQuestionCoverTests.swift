// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import AppKit
  import Testing

  @testable import ArcusisBrowser

  /// What counts as a window over a question. The windows are made up.
  @Suite struct AgentQuestionCoverTests {
    private static let shaar: pid_t = 10
    private static let programs: [pid_t: String] = [
      10: "/Applications/Shaar.app/Contents/MacOS/Shaar",
      20: "/Applications/Example.app/Contents/MacOS/Example",
      30: "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock",
      40:
        "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer",
    ]
    private static let place = CGRect(x: 100, y: 100, width: 480, height: 400)
    private static var question: [String: Any] { window(1, owner: shaar) }

    private static func window(
      _ number: Int, owner: pid_t, name: String = "Example",
      level: CGWindowLevelKey = .floatingWindow,
      at place: CGRect = place, alpha: Double = 1
    ) -> [String: Any] {
      [
        kCGWindowNumber as String: number, kCGWindowOwnerPID as String: Int(owner),
        kCGWindowOwnerName as String: name,
        kCGWindowLayer as String: Int(CGWindowLevelForKey(level)),
        kCGWindowBounds as String: place.dictionaryRepresentation,
        kCGWindowAlpha as String: alpha,
      ]
    }

    private func cover(_ windows: [[String: Any]]?) -> AgentQuestionCover? {
      AgentQuestionCover.find(in: windows, over: 1, at: Self.place, shaar: Self.shaar) {
        Self.programs[$0]
      }
    }

    @Test func aWindowThatMeetsTheQuestionCoversIt() {
      #expect(cover([Self.question]) == nil)
      let corner = CGRect(x: 570, y: 490, width: 200, height: 200)
      let beside = CGRect(x: 580, y: 100, width: 200, height: 200)
      #expect(cover([Self.window(2, owner: 20, at: corner), Self.question]) == .app("Example"))
      #expect(cover([Self.window(2, owner: 20, at: beside), Self.question]) == nil)
      #expect(cover([Self.window(2, owner: 20, alpha: 0), Self.question]) == nil)
      #expect(cover([Self.window(2, owner: 20, alpha: 0.01), Self.question]) != nil)
      #expect(cover([Self.window(2, owner: Self.shaar), Self.question]) == .shaar)
    }

    /// The numbers are the ones of a Mac on which the user looked at the desktop. Nothing lay over
    /// the few points of the question that were still on the screen.
    @Test func aQuestionThatMacOSMovedAsideCannotBeAllowed() {
      let screen = CGRect(x: 0, y: 0, width: 1_024, height: 768)
      let frame = CGRect(x: 544, y: 205, width: 480, height: 532)
      let place = AgentQuestionCover.place(of: frame, on: screen)
      #expect(place == CGRect(x: 544, y: 31, width: 480, height: 532))
      func cover(at shown: CGRect) -> AgentQuestionCover? {
        AgentQuestionCover.find(
          in: [Self.window(1, owner: Self.shaar, at: shown)], over: 1, at: place,
          shaar: Self.shaar)
      }
      #expect(cover(at: place) == nil)
      #expect(cover(at: place.offsetBy(dx: 0.5, dy: -0.5)) == nil)
      #expect(cover(at: CGRect(x: 1_012, y: -144, width: 480, height: 532)) == .elsewhere)
      #expect(cover(at: place.insetBy(dx: 100, dy: 100)) == .elsewhere)
      #expect(cover(at: place.insetBy(dx: -100, dy: -100)) == .elsewhere)
    }

    @Test func withoutAnAnswerOfMacOSTheQuestionCountsAsCovered() {
      #expect(cover(nil) == .unknown)
      #expect(cover([]) == .unknown)
      #expect(cover([Self.window(2, owner: 20)]) == .unknown)
      for key in [kCGWindowBounds, kCGWindowAlpha, kCGWindowLayer, kCGWindowOwnerPID] {
        var window = Self.window(2, owner: 20)
        window[key as String] = nil
        #expect(cover([window, Self.question]) == .app("Example"), "\(key)")
      }
    }

    @Test func theDockTheMenuBarAndThePointerAreNoCover() {
      let whole = CGRect(x: 0, y: 0, width: 1_920, height: 1_080)
      let always: [(pid_t, CGWindowLevelKey)] = [
        (30, .dockWindow), (40, .mainMenuWindow), (40, .cursorWindow),
      ]
      for (owner, level) in always {
        #expect(
          cover([Self.window(2, owner: owner, level: level, at: whole), Self.question]) == nil)
        // The same place and level, and a name that lies.
        let other = Self.window(3, owner: 20, name: "Dock", level: level, at: whole)
        #expect(cover([other, Self.question]) == .app("Dock"))
      }
      for owner: pid_t in [30, 40] {
        #expect(cover([Self.window(2, owner: owner), Self.question]) != nil)
      }
      #expect(
        cover([Self.window(2, owner: 30, level: .cursorWindow), Self.question]) != nil)
    }

    @Test func theNameOfAnAppIsMadeHarmless() {
      let name = "Example\u{202E}\n\u{2033}"
      #expect(
        cover([Self.window(2, owner: 20, name: name), Self.question]) == .app("Example '"))
    }

    /// The places of the system programs are the ones on this Mac. It asks for no window.
    @Test func theProgramsOfTheSystemAreFound() {
      #expect(AgentQuestionCover.program(of: getpid())?.hasPrefix("/") == true)
      #expect(AgentQuestionCover.program(of: -1) == nil)
      for owner: pid_t in [30, 40] {
        #expect(FileManager.default.isExecutableFile(atPath: Self.programs[owner] ?? ""))
      }
    }

    @MainActor @Test func aWindowThatIsNotOnAScreenIsUnknown() {
      let window = NSWindow(
        contentRect: Self.place, styleMask: [.titled], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      #expect(AgentQuestionCover.over(window) == .unknown)
    }
  }
#endif
