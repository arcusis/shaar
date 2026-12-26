// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct LaunchLockupTests {
  private static let small = CGSize(width: 1280, height: 772)
  private static let large = CGSize(width: 2560, height: 1410)

  @Test func theIconComesFirstAndTheNameFollowsInReadingDirection() throws {
    let english = try #require(try drawnArea(at: 4.25, language: .english))
    let hebrew = try #require(try drawnArea(at: 4.25, language: .hebrew))
    #expect(english.maxX < Self.small.width / 2)
    #expect(hebrew.minX > Self.small.width / 2)

    let openingEnglish = try #require(try drawnArea(at: 4.7, language: .english))
    let openingHebrew = try #require(try drawnArea(at: 4.7, language: .hebrew))
    #expect(openingEnglish.minX == english.minX && openingEnglish.maxX > english.maxX)
    #expect(openingHebrew.maxX == hebrew.maxX && openingHebrew.minX < hebrew.minX)

    // The end of the name that is far from the icon is still covered.
    let settledEnglish = try #require(try drawnArea(at: 6.5, language: .english))
    let settledHebrew = try #require(try drawnArea(at: 6.5, language: .hebrew))
    #expect(openingEnglish.maxX < settledEnglish.maxX - 20)
    #expect(openingHebrew.minX > settledHebrew.minX + 20)
  }

  @Test(arguments: [BrowserLanguage.english, .hebrew])
  func theWordsStandInTheMiddleAndGrowWithTheDisplay(language: BrowserLanguage) throws {
    let small = try #require(try drawnArea(at: 6.5, language: language))
    let large = try #require(try drawnArea(at: 6.5, language: language, display: Self.large))
    #expect(abs(small.midX - Self.small.width / 2) < 12)
    #expect(abs(large.midX - Self.large.width / 2) < 24)
    let growth = LaunchLockup.scale(for: Self.large) / LaunchLockup.scale(for: Self.small)
    #expect(abs(large.width / small.width - growth) < 0.05)
  }

  @Test(arguments: [true, false])
  func theWordsHaveLeftWhenTheBrowserAppears(reduceMotion: Bool) throws {
    let timeline = LaunchTimeline.current(reduceMotion: reduceMotion)
    #expect(timeline.wordsLeave + timeline.wordsLeaveDuration <= timeline.browserAppears)
    let before = try drawnArea(at: timeline.wordsLeave, reduceMotion: reduceMotion)
    let after = try drawnArea(at: timeline.browserAppears, reduceMotion: reduceMotion)
    #expect(before != nil)
    #expect(after == nil)
  }

  @Test func theWordsStandStillWithReduceMotion() throws {
    let first = try picture(at: 0, reduceMotion: true).tiffRepresentation
    let last = try picture(
      at: LaunchTimeline.reducedMotion.wordsLeave, reduceMotion: true
    ).tiffRepresentation
    #expect(first != nil && first == last)
  }

  private func picture(
    at elapsed: Double, language: BrowserLanguage = .english, display: CGSize = small,
    reduceMotion: Bool = false
  ) throws -> NSBitmapImageRep {
    let lockup = LaunchLockup(
      elapsed: elapsed, displaySize: display, language: language, reduceMotion: reduceMotion)
    let host = NSHostingView(rootView: lockup.frame(width: display.width, height: display.height))
    host.sizingOptions = []
    host.frame = NSRect(origin: .zero, size: display)
    host.layoutSubtreeIfNeeded()
    let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: picture)
    return picture
  }

  /// The smallest rectangle, in points, around everything that can be seen.
  private func drawnArea(
    at elapsed: Double, language: BrowserLanguage = .english, display: CGSize = small,
    reduceMotion: Bool = false
  ) throws -> CGRect? {
    let picture = try picture(
      at: elapsed, language: language, display: display, reduceMotion: reduceMotion)
    let pixelsPerPoint = CGFloat(picture.pixelsWide) / display.width
    // The icon fades in from 4.0 to 4.8 seconds. Compare the same alpha contour
    // throughout the fade so its shadow cannot move the measured edge by one sample.
    let iconOpacity = reduceMotion ? 1.0 : LaunchEasing.easeOutCubic((elapsed - 4.0) / 0.8)
    let threshold = 0.1 * iconOpacity
    var area = CGRect.null
    for y in stride(from: 0, to: picture.pixelsHigh, by: 2) {
      for x in stride(from: 0, to: picture.pixelsWide, by: 2)
      where (picture.colorAt(x: x, y: y)?.alphaComponent ?? 0) > threshold {
        area = area.union(CGRect(x: x, y: y, width: 2, height: 2))
      }
    }
    guard !area.isNull else { return nil }
    return area.applying(CGAffineTransform(scaleX: 1 / pixelsPerPoint, y: 1 / pixelsPerPoint))
  }
}
