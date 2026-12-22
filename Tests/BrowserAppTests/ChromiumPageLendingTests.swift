// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser

/// A page in its own fullscreen window (#4094) has one owner at every moment.
@MainActor
@Suite
struct ChromiumPageLendingTests {
  private let tab = UUID()
  private let other = UUID()
  private let page = NSView()
  private let home = ChromiumPageContainerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
  private let borrower = ChromiumPageContainerView(
    frame: NSRect(x: 0, y: 0, width: 900, height: 600))

  init() {
    home.select(page, tabID: tab, liveTabs: [tab, other])
    ChromiumPageContainerView.lend(page, tabID: tab, to: borrower)
  }

  @Test func lentPageFillsItsNewContainer() {
    #expect(page.superview === borrower)
    #expect(page.frame == borrower.bounds)
    #expect(home.pageView == nil)
    #expect(ChromiumPageContainerView.isLent(tab))
    ChromiumPageContainerView.returnPage(tabID: tab)
  }

  @Test func updatesOfTheBrowserWindowDoNotTakeThePageBack() {
    #expect(!home.select(page, tabID: tab, liveTabs: [tab, other]))
    #expect(page.superview === borrower)
    let rebuilt = ChromiumPageContainerView()
    rebuilt.select(page, tabID: tab, liveTabs: [tab, other])
    home.dismantle()
    #expect(page.superview === borrower)
    #expect(!page.isHidden)

    ChromiumPageContainerView.returnPage(tabID: tab)
    #expect(page.superview === rebuilt)
    #expect(!ChromiumPageContainerView.isLent(tab))
    rebuilt.dismantle()
  }

  @Test func restoreAfterAnActivationGoesToTheBorrower() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = home
    defer { window.close() }
    // The engine puts the view of an activated tab into the browser window itself.
    home.addSubview(page)
    #expect(ChromiumPageContainerView.restoreSelectedPage(page, tabID: tab, in: window))
    #expect(page.superview === borrower)
    ChromiumPageContainerView.returnPage(tabID: tab)
    #expect(page.superview === home)
    #expect(page.frame == home.bounds)
  }

  @Test func pageOfADeselectedTabWaitsForItsSelection() {
    let otherPage = NSView()
    home.select(otherPage, tabID: other, liveTabs: [tab, other])
    #expect(otherPage.superview === home)
    ChromiumPageContainerView.returnPage(tabID: tab)
    #expect(page.superview == nil)
    #expect(!otherPage.isHidden)

    home.select(page, tabID: tab, liveTabs: [tab, other])
    #expect(page.superview === home)
    #expect(!page.isHidden)
    #expect(otherPage.isHidden)
  }

  @Test func otherPagesAreNotAffected() {
    let otherPage = NSView()
    #expect(home.select(otherPage, tabID: other, liveTabs: [tab, other]))
    #expect(otherPage.superview === home)
    #expect(page.superview === borrower)
    ChromiumPageContainerView.returnPage(tabID: tab)
  }

  @Test func returningTwiceIsHarmless() {
    ChromiumPageContainerView.returnPage(tabID: tab)
    ChromiumPageContainerView.returnPage(tabID: tab)
    #expect(page.superview === home)
  }
}
