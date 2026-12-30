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

  @Test func profileStripScrollStateTracksOverflowAndTargetOffset() {
    let fitting = ProfileStripScrollState(
      ScrollGeometry(
        contentOffset: CGPoint(x: -10, y: 0),
        contentSize: CGSize(width: 240, height: 40),
        contentInsets: EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10),
        containerSize: CGSize(width: 400, height: 40)))
    #expect(!fitting.hasOverflow)
    #expect(!fitting.canScrollLeading)
    #expect(!fitting.canScrollTrailing)

    let atStart = ProfileStripScrollState(
      ScrollGeometry(
        contentOffset: CGPoint(x: -10, y: 0),
        contentSize: CGSize(width: 1200, height: 40),
        contentInsets: EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10),
        containerSize: CGSize(width: 420, height: 40)))
    #expect(atStart.hasOverflow)
    #expect(!atStart.canScrollLeading)
    #expect(atStart.canScrollTrailing)
    #expect(atStart.targetOffsetX(forward: true) > -10)

    let atEnd = ProfileStripScrollState(
      ScrollGeometry(
        contentOffset: CGPoint(x: 790, y: 0),
        contentSize: CGSize(width: 1200, height: 40),
        contentInsets: EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10),
        containerSize: CGSize(width: 420, height: 40)))
    #expect(atEnd.hasOverflow)
    #expect(atEnd.canScrollLeading)
    #expect(!atEnd.canScrollTrailing)
    #expect(atEnd.targetOffsetX(forward: false) < 790)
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

  @Test func overflowingProfileStripCanBeScrolledWithClickButtonsOnly() throws {
    try Self.withAlwaysShowScrollBars {
      let state = try SettingsFixture.fullState(profiles: 12)
      state.navigation.show(.profiles)
      let page = openSettings(state, size: SettingsWindowShell.minimumSize)
      defer { page.close() }
      settle(page)

      let forward = try #require(page.element("settings.profiles.scrollForward"))
      #expect(forward.isEnabled)
      page.press(forward) {
        page.element("settings.profiles.scrollBackward")?.isEnabled == true
      }
      let backward = try #require(page.element("settings.profiles.scrollBackward"))
      #expect(
        backward.isEnabled, "Forward button must scroll the strip so backward becomes enabled")

      page.press(backward) {
        page.element("settings.profiles.scrollBackward")?.isEnabled == false
      }
      #expect(
        page.element("settings.profiles.scrollBackward")?.isEnabled == false,
        "Backward button must scroll back to the start")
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
