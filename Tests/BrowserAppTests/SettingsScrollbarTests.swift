// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

/// Regression tests for Settings scrollbars when macOS always shows scroll bars
/// (`AppleShowScrollBars = Always`, e.g. when an external mouse is attached).
@Suite(.serialized, .keyboardTurn) @MainActor
struct SettingsScrollbarTests {
  private static func withAlwaysShowScrollBars<T>(_ body: () throws -> T) rethrows -> T {
    let previous = UserDefaults.standard.object(forKey: "AppleShowScrollBars")
    UserDefaults.standard.set("Always", forKey: "AppleShowScrollBars")
    defer {
      if let previous {
        UserDefaults.standard.set(previous, forKey: "AppleShowScrollBars")
      } else {
        UserDefaults.standard.removeObject(forKey: "AppleShowScrollBars")
      }
    }
    return try body()
  }

  private func openSettings(
    _ state: BrowserSettingsState,
    size: CGSize = SettingsWindowShell.size,
    direction: LayoutDirection = .leftToRight,
    appearance: NSAppearance.Name = .aqua
  ) -> UnseenPage {
    UnseenPage(
      BrowserSettingsView(state: state)
        .environment(\.layoutDirection, direction),
      size: size,
      appearance: appearance)
  }

  private func allScrollViews(in root: NSView) -> [NSScrollView] {
    var result: [NSScrollView] = []
    if let scrollView = root as? NSScrollView {
      result.append(scrollView)
    }
    for subview in root.subviews {
      result.append(contentsOf: allScrollViews(in: subview))
    }
    return result
  }

  private func settle(_ page: UnseenPage, rounds: Int = 5) {
    for _ in 0..<rounds {
      page.settle()
    }
  }

  @Test func profileStripScrollStateTracksOverflowAndStepTargets() {
    let ids5 = (0..<5).map { _ in UUID() }
    let fitting = ProfileStripScrollState(profileIDs: ids5, visibleIDs: Set(ids5))
    #expect(!fitting.hasOverflow)
    #expect(!fitting.canScrollLeading)
    #expect(!fitting.canScrollTrailing)
    #expect(fitting.stepTarget(forward: true) == nil)
    #expect(fitting.stepTarget(forward: false) == nil)

    let ids12 = (0..<12).map { _ in UUID() }
    let atStart = ProfileStripScrollState(profileIDs: ids12, visibleIDs: Set(ids12.prefix(3)))
    #expect(atStart.hasOverflow)
    #expect(!atStart.canScrollLeading)
    #expect(atStart.canScrollTrailing)
    #expect(atStart.stepTarget(forward: false) == nil)
    let forwardFromStart = atStart.stepTarget(forward: true)
    #expect(forwardFromStart?.id == ids12[3])
    #expect(forwardFromStart?.anchor == .leading)

    let atMiddle = ProfileStripScrollState(profileIDs: ids12, visibleIDs: Set(ids12[4..<7]))
    #expect(atMiddle.hasOverflow)
    #expect(atMiddle.canScrollLeading)
    #expect(atMiddle.canScrollTrailing)
    let forwardFromMiddle = atMiddle.stepTarget(forward: true)
    #expect(forwardFromMiddle?.id == ids12[7])
    #expect(forwardFromMiddle?.anchor == .leading)
    let backwardFromMiddle = atMiddle.stepTarget(forward: false)
    #expect(backwardFromMiddle?.id == ids12[3])
    #expect(backwardFromMiddle?.anchor == .trailing)

    let atEnd = ProfileStripScrollState(profileIDs: ids12, visibleIDs: Set(ids12.suffix(3)))
    #expect(atEnd.hasOverflow)
    #expect(atEnd.canScrollLeading)
    #expect(!atEnd.canScrollTrailing)
    #expect(atEnd.stepTarget(forward: true) == nil)
    let backwardFromEnd = atEnd.stepTarget(forward: false)
    #expect(backwardFromEnd?.id == ids12[8])
    #expect(backwardFromEnd?.anchor == .trailing)
  }

  @Test(arguments: [1, 6, 12])
  func profileStripHidesHorizontalScrollerUnderAlwaysShowScrollBars(profileCount: Int) throws {
    try Self.withAlwaysShowScrollBars {
      let state =
        profileCount == 1
        ? try SettingsFixture.state(profiles: 1)
        : try SettingsFixture.fullState(profiles: profileCount)
      state.navigation.show(.profiles)
      let page = openSettings(state, size: SettingsWindowShell.minimumSize)
      defer { page.close() }
      settle(page)

      let scrollViews = allScrollViews(in: page.host)
      #expect(!scrollViews.isEmpty)
      for scrollView in scrollViews {
        #expect(
          !scrollView.hasHorizontalScroller,
          "Horizontal scroller must stay hidden under AppleShowScrollBars=Always (\(profileCount) profiles)"
        )
        if let scroller = scrollView.horizontalScroller {
          #expect(scroller.isHidden || scroller.frame.height == 0)
        }
      }

      if profileCount == 1 {
        #expect(page.element("settings.profiles.scrollBackward") == nil)
        #expect(page.element("settings.profiles.scrollForward") == nil)
      } else {
        let forward = try #require(
          page.element("settings.profiles.scrollForward"),
          "Overflowing strip (\(profileCount) profiles) must expose forward scroll button")
        #expect(forward.isEnabled)
        let backward = try #require(page.element("settings.profiles.scrollBackward"))
        #expect(!backward.isEnabled)
      }
    }
  }

  @Test(
    arguments: [LayoutDirection.leftToRight, .rightToLeft],
    [5, 12]
  )
  func overflowingProfileStripButtonsWalkStartMiddleAndEnd(
    direction: LayoutDirection, profileCount: Int
  ) throws {
    try Self.withAlwaysShowScrollBars {
      let state = try SettingsFixture.fullState(profiles: profileCount)
      state.navigation.show(.profiles)
      let page = openSettings(state, size: SettingsWindowShell.minimumSize, direction: direction)
      defer { page.close() }
      settle(page)

      let initialForward = try #require(page.element("settings.profiles.scrollForward"))
      let initialBackward = try #require(page.element("settings.profiles.scrollBackward"))
      #expect(initialForward.text == SettingsL10n.string("More profiles"))
      #expect(initialBackward.text == SettingsL10n.string("Previous profiles"))
      if direction == .rightToLeft {
        #expect(
          initialForward.frame.minX < initialBackward.frame.minX,
          "Forward button sits on the left in RTL")
      } else {
        #expect(
          initialBackward.frame.minX < initialForward.frame.minX,
          "Backward button sits on the left in LTR")
      }
      #expect(
        initialForward.isEnabled,
        "Forward button must start enabled (\(direction), \(profileCount))")
      #expect(
        !initialBackward.isEnabled,
        "Backward button must start disabled (\(direction), \(profileCount))")

      // One forward press advances off the leading edge.
      page.press(initialForward) {
        page.element("settings.profiles.scrollBackward")?.isEnabled == true
      }
      #expect(
        page.element("settings.profiles.scrollBackward")?.isEnabled == true,
        "Backward button must become enabled after first forward press (\(direction), \(profileCount))"
      )
      if profileCount == 12 {
        #expect(
          page.element("settings.profiles.scrollForward")?.isEnabled == true,
          "12-profile strip must be in the middle with both arrows enabled after first forward press (\(direction))"
        )
      }

      // Advance forward until reaching the trailing end.
      for _ in 0..<10 {
        guard let fwd = page.element("settings.profiles.scrollForward"), fwd.isEnabled else {
          break
        }
        page.press(fwd) { true }
        settle(page, rounds: 3)
      }
      #expect(
        page.element("settings.profiles.scrollForward")?.isEnabled == false,
        "Forward button must become disabled at trailing end (\(direction), \(profileCount))")
      #expect(
        page.element("settings.profiles.scrollBackward")?.isEnabled == true,
        "Backward button must remain enabled at trailing end (\(direction), \(profileCount))")

      // Walk backward until returning to the leading start.
      for _ in 0..<10 {
        guard let bwd = page.element("settings.profiles.scrollBackward"), bwd.isEnabled else {
          break
        }
        page.press(bwd) { true }
        settle(page, rounds: 3)
      }
      #expect(
        page.element("settings.profiles.scrollBackward")?.isEnabled == false,
        "Backward button must become disabled back at leading start (\(direction), \(profileCount))"
      )
      #expect(
        page.element("settings.profiles.scrollForward")?.isEnabled == true,
        "Forward button must be enabled back at leading start (\(direction), \(profileCount))")
    }
  }

  @Test func captureRealWindowProofsUnderAlwaysShowScrollBars() throws {
    guard let captureDir = ProcessInfo.processInfo.environment["SHAAR_4611_CAPTURE_DIR"],
      !captureDir.isEmpty
    else { return }
    let folder = URL(fileURLWithPath: captureDir, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    try Self.withAlwaysShowScrollBars {
      struct Spec {
        let filename: String
        let profiles: Int
        let size: CGSize
        let appearance: NSAppearance.Name
        let colorScheme: ColorScheme
        let direction: LayoutDirection
        let scrollToMiddle: Bool
      }
      let specs: [Spec] = [
        Spec(
          filename: "4611-profiles-5-usual-light.png", profiles: 5,
          size: SettingsWindowShell.size, appearance: .aqua, colorScheme: .light,
          direction: .leftToRight, scrollToMiddle: false),
        Spec(
          filename: "4611-profiles-5-usual-dark.png", profiles: 5,
          size: SettingsWindowShell.size, appearance: .darkAqua, colorScheme: .dark,
          direction: .leftToRight, scrollToMiddle: false),
        Spec(
          filename: "4611-profiles-5-min-light.png", profiles: 5,
          size: SettingsWindowShell.minimumSize, appearance: .aqua, colorScheme: .light,
          direction: .leftToRight, scrollToMiddle: false),
        Spec(
          filename: "4611-profiles-12-usual-light.png", profiles: 12,
          size: SettingsWindowShell.size, appearance: .aqua, colorScheme: .light,
          direction: .leftToRight, scrollToMiddle: false),
        Spec(
          filename: "4611-profiles-12-usual-dark.png", profiles: 12,
          size: SettingsWindowShell.size, appearance: .darkAqua, colorScheme: .dark,
          direction: .leftToRight, scrollToMiddle: false),
        Spec(
          filename: "4611-profiles-12-min-light.png", profiles: 12,
          size: SettingsWindowShell.minimumSize, appearance: .aqua, colorScheme: .light,
          direction: .leftToRight, scrollToMiddle: false),
        Spec(
          filename: "4611-profiles-12-min-dark.png", profiles: 12,
          size: SettingsWindowShell.minimumSize, appearance: .darkAqua, colorScheme: .dark,
          direction: .leftToRight, scrollToMiddle: false),
        Spec(
          filename: "4611-profiles-12-hebrew-middle-light.png", profiles: 12,
          size: SettingsWindowShell.size, appearance: .aqua, colorScheme: .light,
          direction: .rightToLeft, scrollToMiddle: true),
        Spec(
          filename: "4611-profiles-12-hebrew-middle-dark.png", profiles: 12,
          size: SettingsWindowShell.size, appearance: .darkAqua, colorScheme: .dark,
          direction: .rightToLeft, scrollToMiddle: true),
      ]
      for spec in specs {
        let state = try SettingsFixture.fullState(profiles: spec.profiles)
        state.navigation.show(.profiles)
        if spec.scrollToMiddle {
          state.selectProfile(state.profiles[spec.profiles / 2].id)
        }
        let view = BrowserSettingsView(state: state)
          .environment(\.layoutDirection, spec.direction)
          .environment(\.colorScheme, spec.colorScheme)
        let capture = TitledWindowCapture(view, size: spec.size, appearance: spec.appearance)
        defer { capture.close() }
        for _ in 0..<5 {
          capture.host.layoutSubtreeIfNeeded()
          RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        }
        _ = try capture.render(to: folder.appending(path: spec.filename))
      }
    }
  }

  @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
  func everySettingsPageHasNoHorizontalScrollerUnderAlwaysShowScrollBars(
    direction: LayoutDirection
  ) throws {
    try Self.withAlwaysShowScrollBars {
      let state = try SettingsFixture.fullState(profiles: 12)
      for size in [SettingsWindowShell.minimumSize, SettingsWindowShell.size] {
        for section in BrowserSettingsSection.allCases {
          state.navigation.show(section)
          let page = openSettings(state, size: size, direction: direction)
          defer { page.close() }
          settle(page, rounds: 3)

          #expect(page.host.bounds.size == size, "\(section) at \(size)")
          for scrollView in allScrollViews(in: page.host) {
            #expect(
              !scrollView.hasHorizontalScroller,
              "\(section) (\(direction), \(size)) must not show a horizontal scroller under Always")
          }

          let split = try #require(page.host.firstDescendant(of: NSSplitView.self))
          let sidebar = try #require(
            split.arrangedSubviews.map(\.frame).min { $0.width < $1.width })
          let room = direction == .leftToRight ? sidebar.maxX...size.width : 0...sidebar.minX
          let names = Set(state.profiles.map(\.name))
          for element in page.elements
          where element.role == .staticText && !element.text.isEmpty
            && !names.contains(element.text)
          {
            #expect(
              element.frame.minX >= room.lowerBound - 1
                && element.frame.maxX <= room.upperBound + 1,
              "\(section) (\(direction), \(size)): \(element.text) at \(element.frame)")
          }
        }
      }
    }
  }
}
