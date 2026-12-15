// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import XCTest

@testable import ArcusisBrowser

final class BrowserChromeLayoutTests: XCTestCase {
  func testReduceMotionOverrideCannotDisableTheSystemSetting() {
    XCTAssertFalse(BrowserChromeAccessibilityOverrides().reduceMotionEnabled(systemSetting: false))
    XCTAssertTrue(
      BrowserChromeAccessibilityOverrides(reduceMotion: true)
        .reduceMotionEnabled(systemSetting: false))
    XCTAssertTrue(
      BrowserChromeAccessibilityOverrides(reduceMotion: false)
        .reduceMotionEnabled(systemSetting: true))
    XCTAssertTrue(BrowserChromeAccessibilityOverrides().reduceMotionEnabled(systemSetting: true))
  }

  func testLibraryWidthsPreservePageSliver() {
    XCTAssertEqual(BrowserChromeLayout.libraryWidth(windowWidth: 1200, spaces: false), 388)
    XCTAssertEqual(BrowserChromeLayout.libraryWidth(windowWidth: 1200, spaces: true), 1176)
    XCTAssertEqual(BrowserChromeLayout.libraryWidth(windowWidth: 300, spaces: false), 276)
    XCTAssertEqual(BrowserChromeLayout.libraryWidth(windowWidth: 10, spaces: true), 0)
  }

  func testLauncherCentersOverWebContentWithSidebarVisible() {
    let content = CGRect(x: 240, y: 55, width: 950, height: 715)
    let frame = BrowserChromeLayout.commandPanelFrame(in: content, resultCount: 8)

    XCTAssertEqual(frame.midX, content.midX)
    XCTAssertEqual(frame.midY, content.midY)
    XCTAssertEqual(frame.width, 580)
  }

  func testMinimumWindowKeepsLauncherInsideWebContent() {
    let content = CGRect(x: 240, y: 55, width: 510, height: 455)
    let frame = BrowserChromeLayout.commandPanelFrame(in: content, resultCount: 8)

    XCTAssertLessThanOrEqual(frame.width, content.width)
    XCTAssertLessThanOrEqual(frame.height, content.height)
    XCTAssertGreaterThanOrEqual(frame.minX, content.minX)
    XCTAssertLessThanOrEqual(frame.maxX, content.maxX)
    XCTAssertGreaterThanOrEqual(frame.minY, content.minY)
    XCTAssertLessThanOrEqual(frame.maxY, content.maxY)
    XCTAssertEqual(frame.midY, content.midY)
  }

  func testHiddenSidebarCentersOverInsetPageArea() {
    let content = CGRect(x: 10, y: 55, width: 1180, height: 715)
    let frame = BrowserChromeLayout.commandPanelFrame(in: content, resultCount: 8)

    XCTAssertEqual(frame.midX, content.midX)
    XCTAssertEqual(frame.midY, content.midY)
  }

  func testFindBarMovesLauncherCenterIntoRemainingPageHeight() {
    let content = CGRect(x: 240, y: 105, width: 510, height: 405)
    let frame = BrowserChromeLayout.commandPanelFrame(in: content, resultCount: 20)

    XCTAssertEqual(frame.midY, content.midY)
    XCTAssertGreaterThanOrEqual(frame.minY, content.minY)
    XCTAssertLessThanOrEqual(frame.maxY, content.maxY)
  }

  func testNarrowContentConstrainsPanelWidth() {
    let content = CGRect(x: 240, y: 55, width: 510, height: 455)
    let frame = BrowserChromeLayout.commandPanelFrame(in: content, resultCount: 4)

    XCTAssertEqual(frame.width, 510)
    XCTAssertEqual(frame.midX, content.midX)
  }

  func testTallResultsUseAvailableHeightAndRemainCentered() {
    let content = CGRect(x: 10, y: 55, width: 1180, height: 1135)
    let frame = BrowserChromeLayout.commandPanelFrame(in: content, resultCount: 100)

    XCTAssertEqual(
      frame.height,
      BrowserChromeLayout.commandChromeHeight + BrowserChromeLayout.preferredResultsHeight)
    XCTAssertEqual(frame.midY, content.midY)
  }

  func testNoResultsShowsOnlyTheSearchRow() {
    let content = CGRect(x: 10, y: 55, width: 1180, height: 715)
    let frame = BrowserChromeLayout.commandPanelFrame(in: content, resultCount: 0)

    XCTAssertEqual(frame.height, BrowserChromeLayout.commandSearchHeight)
    XCTAssertEqual(
      BrowserChromeLayout.commandResultsHeight(resultCount: 0, availableHeight: frame.height), 0)
  }

  func testShortWindowBoundsResultsToRemainingPanelHeight() {
    let content = CGRect(x: 10, y: 105, width: 980, height: 185)
    let frame = BrowserChromeLayout.commandPanelFrame(in: content, resultCount: 100)

    XCTAssertLessThanOrEqual(frame.height, content.height)
    XCTAssertEqual(frame.midY, content.midY)
  }

  func testContainerFrameSamplerRequiresTwoConsecutiveStableSamples() {
    var sampler = StableContainerFrameSampler(tolerance: 0.25)
    let initial = CGRect(x: 205, y: 45, width: 984, height: 700)
    XCTAssertFalse(sampler.sample(initial))
    XCTAssertFalse(sampler.sample(CGRect(x: 207, y: 45, width: 984, height: 700)))
    XCTAssertFalse(sampler.sample(CGRect(x: 208, y: 45, width: 984, height: 700)))
    XCTAssertTrue(sampler.sample(CGRect(x: 208.1, y: 45, width: 984, height: 700)))
  }

  func testContainerFrameSamplerResetsStabilityWhenFrameMoves() {
    var sampler = StableContainerFrameSampler(tolerance: 0.25)
    let frame = CGRect(x: 208, y: 45, width: 984, height: 700)
    XCTAssertFalse(sampler.sample(frame))
    XCTAssertTrue(sampler.sample(frame))
    XCTAssertFalse(sampler.sample(CGRect(x: 208, y: 45, width: 983, height: 700)))
    XCTAssertTrue(sampler.sample(CGRect(x: 208, y: 45, width: 983, height: 700)))
  }

  func testToolbarSharesTheTitlebarExceptInFullScreen() {
    XCTAssertEqual(
      BrowserChromeLayout.chromePlacement(isHTMLFullscreen: false, isWindowFullScreen: false),
      .titlebar)
    XCTAssertEqual(
      BrowserChromeLayout.chromePlacement(isHTMLFullscreen: false, isWindowFullScreen: true),
      .pageCard)
    XCTAssertEqual(
      BrowserChromeLayout.chromePlacement(isHTMLFullscreen: true, isWindowFullScreen: false),
      .hidden)
    XCTAssertEqual(
      BrowserChromeLayout.chromePlacement(isHTMLFullscreen: true, isWindowFullScreen: true),
      .hidden)
  }

  func testTitlebarRowMatchesTheSystemTitlebarAndFitsItsControls() {
    XCTAssertEqual(BrowserChromeLayout.titlebarRowHeight(titlebarHeight: 32), 32)
    XCTAssertEqual(BrowserChromeLayout.titlebarRowHeight(titlebarHeight: 28), 28)
    XCTAssertEqual(
      BrowserChromeLayout.titlebarRowHeight(titlebarHeight: 22),
      BrowserChromeLayout.toolbarControlHeight)
    XCTAssertEqual(
      BrowserChromeLayout.titlebarRowHeight(titlebarHeight: 0),
      BrowserChromeLayout.toolbarRowHeight)
    XCTAssertEqual(BrowserChromeLayout.titlebarRowOverflow(titlebarHeight: 32), 0)
    XCTAssertEqual(BrowserChromeLayout.titlebarRowOverflow(titlebarHeight: 22), 6)
    XCTAssertEqual(
      BrowserChromeLayout.titlebarRowOverflow(titlebarHeight: 0),
      BrowserChromeLayout.toolbarRowHeight)
  }

  func testTitlebarInsetsNeedMeasuredTrafficLights() {
    XCTAssertEqual(BrowserChromeLayout.titlebarInsets(trafficLights: nil, windowWidth: 900), .zero)
    XCTAssertEqual(
      BrowserChromeLayout.titlebarInsets(trafficLights: .zero, windowWidth: 900), .zero)
    XCTAssertEqual(
      BrowserChromeLayout.titlebarInsets(
        trafficLights: CGRect(x: 9, y: 9, width: 60, height: 14), windowWidth: 0), .zero)
    let insets = BrowserChromeLayout.titlebarInsets(
      trafficLights: CGRect(x: 9, y: 677, width: 60, height: 14), windowWidth: 1_200)
    XCTAssertEqual(insets, TitlebarInsets(left: 78, right: 0))
    // The sidebar toggle keeps its position after the row's edge padding.
    XCTAssertEqual(insets.left + 6, BrowserChromeLayout.titlebarToggleLeading)
  }

  func testWebContentStartsBelowTheCardInsetWhenTheToolbarSharesTheTitlebar() {
    XCTAssertEqual(
      BrowserChromeLayout.webContentTop(placement: .titlebar), BrowserChromeLayout.pageCardInset)
    XCTAssertEqual(
      BrowserChromeLayout.webContentTop(placement: .titlebar, titlebarRowOverflow: 34), 42)
    XCTAssertEqual(BrowserChromeLayout.webContentTop(placement: .pageCard), 43)
    XCTAssertEqual(
      BrowserChromeLayout.webContentTop(placement: .pageCard, findBarVisible: true), 93)
    XCTAssertEqual(
      BrowserChromeLayout.webContentTop(placement: .titlebar, findBarVisible: true), 58)
    XCTAssertEqual(
      BrowserChromeLayout.webContentTop(placement: .hidden, findBarVisible: true), 0)
  }

  func testTitlebarRowGivesTheWebContentTheToolbarRowsHeight() {
    let size = CGSize(width: 1_200, height: 748)
    let titlebar = BrowserChromeLayout.initialWebContentFrame(
      size: size, sidebarVisible: true, isRightToLeft: false, findBarVisible: false)
    let card = BrowserChromeLayout.initialWebContentFrame(
      size: size, sidebarVisible: true, isRightToLeft: false, findBarVisible: false,
      placement: .pageCard)
    XCTAssertEqual(titlebar, CGRect(x: 208, y: 8, width: 984, height: 732))
    XCTAssertEqual(titlebar.height - card.height, BrowserChromeLayout.pageCardToolbarHeight)
    XCTAssertEqual(titlebar.maxY, card.maxY)

    let borderless = BrowserChromeLayout.initialWebContentFrame(
      size: size, sidebarVisible: false, isRightToLeft: true, findBarVisible: true,
      titlebarRowOverflow: BrowserChromeLayout.toolbarRowHeight)
    XCTAssertEqual(borderless.minX, 8)
    XCTAssertEqual(borderless.minY, 92)
    let command = BrowserChromeLayout.commandPanelFrame(in: borderless, resultCount: 6)
    XCTAssertTrue(borderless.contains(command))
  }

  func testTitlebarInsetsMapToLeadingAndTrailingByDirection() {
    let insets = TitlebarInsets(left: 78, right: 12)
    XCTAssertEqual(insets.leading(isRightToLeft: false), 78)
    XCTAssertEqual(insets.trailing(isRightToLeft: false), 12)
    XCTAssertEqual(insets.leading(isRightToLeft: true), 12)
    XCTAssertEqual(insets.trailing(isRightToLeft: true), 78)
  }
}
