// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics

enum BrowserChromeLayout {
  static let sidebarWidth: CGFloat = 200
  static let libraryRailWidth: CGFloat = 88
  static let libraryPanelWidth: CGFloat = 300
  static let libraryPageSliver: CGFloat = 24

  static func libraryWidth(windowWidth: CGFloat, spaces: Bool) -> CGFloat {
    let available = max(0, windowWidth - libraryPageSliver)
    return spaces ? available : min(libraryRailWidth + libraryPanelWidth, available)
  }
  static let pageCardInset: CGFloat = 8
  static let pageCardRadius: CGFloat = 10
  static let extensionDrawerMinWidth: CGFloat = 340
  static let extensionDrawerMaxWidth: CGFloat = 420
  static let extensionDrawerMinPageWidth: CGFloat = 320

  /// Width of the docked extension drawer beside the active page.
  /// - When the Library drawer is open (`libraryIsOpen == true`), the extension hides (`0`,
  ///   staying alive and returning when Library closes) if there is not enough room for Library,
  ///   `extensionDrawerMinPageWidth`, and `extensionDrawerMinWidth`.
  /// - When the Library drawer is closed (`libraryIsOpen == false`), an open extension is always
  ///   visible: it takes its preferred width (`340...420`) when the page still gets at least
  ///   `extensionDrawerMinPageWidth`, or `min(extensionDrawerMinWidth, available)` in narrower
  ///   windows (for example half-screen MacBook at 855pt with sidebar).
  static func extensionDrawerWidth(
    windowWidth: CGFloat, leadingWidth: CGFloat, libraryIsOpen: Bool = false,
    preferredWidth: CGFloat = 380
  ) -> CGFloat {
    let available = max(0, windowWidth - leadingWidth)
    guard available > 0 else { return 0 }
    let maxDrawerWithMinPage = available - extensionDrawerMinPageWidth
    let clampedPreferred = min(
      extensionDrawerMaxWidth, max(extensionDrawerMinWidth, preferredWidth))
    if maxDrawerWithMinPage >= extensionDrawerMinWidth {
      return min(clampedPreferred, maxDrawerWithMinPage)
    }
    if libraryIsOpen {
      return 0
    }
    return min(extensionDrawerMinWidth, available)
  }
  static let titlebarToggleLeading: CGFloat = 84
  /// The page toolbar row when it sits inside the page card (full screen) or the window has no
  /// titlebar to share.
  static let toolbarRowHeight: CGFloat = 34
  /// Tallest toolbar control; a titlebar row is never shorter than this.
  static let toolbarControlHeight: CGFloat = 28
  /// Below this width, which only popups reach, the titlebar row keeps room for the address.
  static let compactTitlebarRowWidth: CGFloat = 600
  /// Space between the traffic lights and the first control of the titlebar row.
  static let trafficLightsClearance: CGFloat = 9
  /// The page toolbar row plus the divider beneath it, inside the page card.
  static let pageCardToolbarHeight: CGFloat = toolbarRowHeight + 1
  /// The Find bar plus the divider beneath it.
  static let findBarHeight: CGFloat = 50
  /// Full screen has no titlebar: the toggle gets its own row at the sidebar's top-left.
  static let fullScreenToggleRowHeight: CGFloat = 36
  static let fullScreenToggleLeading: CGFloat = 12
  static let preferredCommandWidth: CGFloat = 580
  static let commandSearchHeight: CGFloat = 60
  /// Search row, two separators and footer when results are visible.
  static let commandChromeHeight: CGFloat = 94
  static let preferredResultsHeight: CGFloat = 396
  static let minimumResultsHeight: CGFloat = 76
  static let resultRowHeight: CGFloat = 38
  static let resultSectionHeaderHeight: CGFloat = 26

  static func pageWidth(windowWidth: CGFloat, leadingWidth: CGFloat) -> CGFloat {
    max(0, windowWidth - leadingWidth)
  }

  // SwiftUI mirrors horizontal offsets with layout direction.
  static let hiddenSidebarOffset = -sidebarWidth

  /// Where the page toolbar row goes. A window titlebar holds it beside the traffic lights;
  /// window full screen has no titlebar, so it stays inside the page card; HTML full screen
  /// hides it.
  static func chromePlacement(
    isHTMLFullscreen: Bool, isWindowFullScreen: Bool
  ) -> BrowserChromePlacement {
    if isHTMLFullscreen { return .hidden }
    return isWindowFullScreen ? .pageCard : .titlebar
  }

  /// The titlebar row matches the system titlebar so its controls center on the traffic lights.
  /// A window without a titlebar (borderless previews) gets the regular toolbar height.
  static func titlebarRowHeight(titlebarHeight: CGFloat) -> CGFloat {
    titlebarHeight > 0 ? max(titlebarHeight, toolbarControlHeight) : toolbarRowHeight
  }

  /// How far the titlebar row reaches below the window's own titlebar safe area.
  static func titlebarRowOverflow(titlebarHeight: CGFloat) -> CGFloat {
    titlebarRowHeight(titlebarHeight: titlebarHeight) - max(0, titlebarHeight)
  }

  /// Physical space kept free at each end of the titlebar row so no control sits on or beside
  /// the traffic lights. The lights stay on the left in right-to-left windows, so this follows
  /// their measured frame (window coordinates), never the layout direction.
  static func titlebarInsets(trafficLights: CGRect?, windowWidth: CGFloat) -> TitlebarInsets {
    guard let lights = trafficLights, !lights.isEmpty, windowWidth > 0 else { return .zero }
    if lights.midX <= windowWidth / 2 {
      return TitlebarInsets(left: max(0, lights.maxX + trafficLightsClearance), right: 0)
    }
    let right = windowWidth - lights.minX + trafficLightsClearance
    return TitlebarInsets(left: 0, right: max(0, right))
  }

  /// The page content frame before the first layout pass reports it, in the window's
  /// coordinate space below its titlebar safe area.
  static func initialWebContentFrame(
    size: CGSize, sidebarVisible: Bool, isRightToLeft: Bool, findBarVisible: Bool,
    placement: BrowserChromePlacement = .titlebar, titlebarRowOverflow: CGFloat = 0
  ) -> CGRect {
    let pageInset = pageCardInset
    let sidebar = sidebarVisible ? sidebarWidth : 0
    let x = (isRightToLeft ? pageInset : sidebar + pageInset)
    let contentTop = webContentTop(
      placement: placement, titlebarRowOverflow: titlebarRowOverflow,
      findBarVisible: findBarVisible)
    return CGRect(
      x: x, y: contentTop, width: max(0, size.width - sidebar - 2 * pageInset),
      height: max(0, size.height - contentTop - pageInset))
  }

  /// Everything around the web content of a window whose sidebar is hidden: the titlebar row and
  /// the page card's insets. A window of this size plus a page's size shows the page at that size.
  static func popupChromeSize(titlebarHeight: CGFloat) -> CGSize {
    let contentTop = webContentTop(
      placement: .titlebar,
      titlebarRowOverflow: titlebarRowOverflow(titlebarHeight: titlebarHeight))
    return CGSize(
      width: 2 * pageCardInset, height: titlebarHeight + contentTop + pageCardInset)
  }

  /// Top of the web content below the titlebar safe area: the page card inset, plus whatever
  /// chrome the card itself holds.
  static func webContentTop(
    placement: BrowserChromePlacement, titlebarRowOverflow: CGFloat = 0,
    findBarVisible: Bool = false
  ) -> CGFloat {
    let find = findBarVisible && placement != .hidden ? findBarHeight : 0
    switch placement {
    case .titlebar: return max(0, titlebarRowOverflow) + pageCardInset + find
    case .pageCard: return pageCardInset + pageCardToolbarHeight + find
    case .hidden: return 0
    }
  }

  static func commandPanelFrame(
    in webContent: CGRect,
    resultCount: Int = 0,
    headerCount: Int = 0
  ) -> CGRect {
    let width = min(preferredCommandWidth, webContent.width)
    let resultsHeight = commandResultsHeight(
      resultCount: resultCount, headerCount: headerCount, availableHeight: webContent.height)
    let chromeHeight = resultCount == 0 ? commandSearchHeight : commandChromeHeight
    let height = min(chromeHeight + resultsHeight, webContent.height)

    return CGRect(
      x: webContent.midX - width / 2,
      y: webContent.midY - height / 2,
      width: width,
      height: height
    )
  }

  static func commandResultsHeight(
    resultCount: Int, headerCount: Int = 0, availableHeight: CGFloat
  ) -> CGFloat {
    guard resultCount > 0 else { return 0 }
    let availableResultsHeight = max(0, availableHeight - commandChromeHeight)
    let contentHeight =
      CGFloat(resultCount) * resultRowHeight + CGFloat(headerCount) * resultSectionHeaderHeight
    let naturalHeight = min(
      max(contentHeight + 16, minimumResultsHeight),
      preferredResultsHeight
    )
    return min(naturalHeight, availableResultsHeight)
  }
}

enum BrowserChromePlacement: Equatable {
  case titlebar
  case pageCard
  case hidden
}

/// Physical (not leading/trailing) space at the ends of the titlebar row.
struct TitlebarInsets: Equatable {
  static let zero = TitlebarInsets(left: 0, right: 0)

  var left: CGFloat
  var right: CGFloat

  func leading(isRightToLeft: Bool) -> CGFloat { isRightToLeft ? right : left }
  func trailing(isRightToLeft: Bool) -> CGFloat { isRightToLeft ? left : right }
}

struct StableContainerFrameSampler {
  private(set) var previousFrame: CGRect?
  private(set) var consecutiveStableSamples = 0
  let tolerance: CGFloat

  init(tolerance: CGFloat = 0.25) {
    self.tolerance = tolerance
  }

  mutating func sample(_ frame: CGRect) -> Bool {
    guard let previousFrame else {
      self.previousFrame = frame
      consecutiveStableSamples = 1
      return false
    }

    let stable =
      abs(frame.minX - previousFrame.minX) <= tolerance
      && abs(frame.minY - previousFrame.minY) <= tolerance
      && abs(frame.width - previousFrame.width) <= tolerance
      && abs(frame.height - previousFrame.height) <= tolerance
    self.previousFrame = frame
    consecutiveStableSamples = stable ? consecutiveStableSamples + 1 : 1
    return stable && consecutiveStableSamples >= 2
  }
}
