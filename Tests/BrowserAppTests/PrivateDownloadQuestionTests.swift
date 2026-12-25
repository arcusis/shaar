// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser

/// A download ends with the last window of its context, so the window asks before a page ends.
@Suite(.timeLimit(.minutes(1))) @MainActor
struct PrivateDownloadQuestionTests {
  enum Way: CaseIterable { case command, redButton, lastTab, sidebar }

  private func close(_ fixture: PrivateLeaveFixture, _ way: Way) {
    switch way {
    case .command: fixture.close(.command)
    case .redButton: fixture.close(.redButton)
    case .lastTab: fixture.host.perform(.closeTab)
    case .sidebar: fixture.owner.store.closeTab(fixture.front)
    }
  }

  @Test(arguments: Way.allCases)
  func theWindowStaysWithItsPageUntilTheUserAgrees(way: Way) async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    fixture.runtime.downloads = 1
    let page = fixture.front
    for _ in 0..<2 {
      close(fixture, way)
      close(fixture, way)
      #expect(await fixture.reaches { fixture.alerts.open.count == 1 })
      #expect(fixture.alerts.open.first?.1 === fixture.owner.window)
      fixture.alerts.open.removeFirst().2(.alertSecondButtonReturn)
      await fixture.settle()
      #expect(fixture.runtime.ended.isEmpty && fixture.runtime.pagesAtCancel.isEmpty)
      #expect(fixture.runtime.downloads == 1 && fixture.owner.page.liveTabs == [page])
    }
    close(fixture, way)
    #expect(await fixture.reaches { fixture.alerts.open.count == 1 })
    fixture.alerts.open.removeFirst().2(.alertFirstButtonReturn)
    #expect(await fixture.reaches { fixture.host.ownedWindows.isEmpty })
    #expect(fixture.runtime.pagesAtCancel == [0])
    #expect(fixture.runtime.cancelled == [fixture.owner.contextID])
    #expect(fixture.alerts.open.isEmpty)
  }

  /// The page may still want to stay, and then its download goes on.
  @Test func aPageThatStaysKeepsItsDownload() async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    fixture.runtime.downloads = 2
    fixture.runtime.asking = [fixture.front]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.alerts.open.count == 1 })
    fixture.alerts.open.removeFirst().2(.alertFirstButtonReturn)
    #expect(await fixture.reaches { fixture.question == fixture.front })
    fixture.answer(leave: false)
    await fixture.settle()
    #expect(fixture.runtime.downloads == 2 && fixture.host.windowCount == 1)
  }

  /// Three tabs close at once, and one of them wants to stay.
  @Test(arguments: [false, true], [0, 1])
  func aPageThatAsksIsAnsweredForItself(leave: Bool, downloads: Int) async throws {
    let fixture = try PrivateLeaveFixture(pages: 3)
    defer { fixture.host.detach() }
    let (asks, last) = (fixture.tabs[0], fixture.tabs[2])
    fixture.runtime.downloads = downloads
    fixture.runtime.asking = [asks]
    fixture.owner.store.clearTodayTabs(in: fixture.owner.store.session.selectedSpaceID)
    if downloads == 1 {
      #expect(await fixture.reaches { fixture.alerts.open.count == 1 })
      #expect(fixture.owner.page.liveTabs == [asks, last])
      fixture.alerts.open.removeFirst().2(.alertFirstButtonReturn)
    }
    #expect(await fixture.reaches { fixture.owner.page.liveTabs == [asks] })
    #expect(await fixture.reaches { fixture.question == asks })
    fixture.answer(leave: leave)
    if leave {
      #expect(await fixture.reaches { fixture.host.ownedWindows.isEmpty })
    } else {
      await fixture.settle()
      #expect(fixture.tabs == [asks] && fixture.runtime.downloads == downloads)
    }
  }

  @Test(arguments: Way.allCases)
  func withoutADownloadNothingIsAsked(way: Way) async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    close(fixture, way)
    #expect(await fixture.reaches { fixture.host.ownedWindows.isEmpty })
    #expect(fixture.alerts.open.isEmpty)
    #expect(fixture.runtime.asked == [fixture.owner.contextID])
  }

  @Test func anEngineThatDoesNotAnswerHoldsNoWindow() async throws {
    let fixture = try PrivateLeaveFixture(pages: 2)
    defer { fixture.host.detach() }
    fixture.host.downloadQuestion.patience = .milliseconds(50)
    fixture.runtime.tellsDownloads = false
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.host.ownedWindows.isEmpty })
    #expect(fixture.runtime.asked.count == 1 && fixture.alerts.open.isEmpty)
  }

  @Test func onlyTheLastWindowOfAProfileAsks() async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    try fixture.host.openWindow()
    #expect(await fixture.reaches { fixture.host.windowCount == 2 })
    fixture.runtime.downloads = 1
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.host.windowCount == 1 })
    #expect(fixture.runtime.asked.isEmpty && fixture.runtime.downloads == 1)

    let last = try #require(fixture.host.ownedWindows.first)
    last.window.performClose(nil)
    #expect(await fixture.reaches { fixture.alerts.open.count == 1 })
    #expect(fixture.alerts.open.first?.1 === last.window)
  }

  /// The page of the other window is asked whether to leave, so that window may end too.
  @Test(arguments: [false, true])
  func aWindowThatLosesItsLastPageDoesNotKeepTheDownload(stays: Bool) async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    let first = fixture.owner
    fixture.runtime.downloads = 1
    fixture.runtime.asking = [fixture.front]
    let firstWindow = fixture.runtime.windowID
    try fixture.host.openWindow()
    #expect(await fixture.reaches { fixture.host.windowCount == 2 })
    let second = try #require(fixture.host.ownedWindows.first { $0.windowID != first.windowID })
    fixture.runtime.windowID = firstWindow
    first.store.closeTab(fixture.front)
    #expect(await fixture.reaches { fixture.question == fixture.front })
    #expect(fixture.alerts.open.isEmpty)
    if stays {
      fixture.answer(leave: false)
      #expect(await fixture.reaches { fixture.question == nil })
    }

    second.store.closeTab(try #require(second.store.session.selectedPage?.tab.id))
    if stays {
      #expect(await fixture.reaches { fixture.host.windowCount == 1 })
      #expect(fixture.alerts.open.isEmpty && fixture.runtime.downloads == 1)
    } else {
      #expect(await fixture.reaches { fixture.alerts.open.count == 1 })
      #expect(fixture.alerts.open.first?.1 === second.window)
    }
  }

  /// Its downloads ended with it, so a question would not be true any more.
  @Test func aPageThatClosesItselfTakesTheWindowWithIt() async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    fixture.runtime.downloads = 1
    fixture.runtime.end(fixture.front)
    #expect(await fixture.reaches { fixture.host.ownedWindows.isEmpty })
    #expect(fixture.runtime.asked.isEmpty && fixture.alerts.open.isEmpty)
  }

  @Test func closingAllTabsAtOnceAsksBeforeTheLastOne() async throws {
    let fixture = try PrivateLeaveFixture(pages: 3)
    defer { fixture.host.detach() }
    fixture.runtime.downloads = 1
    let last = try #require(fixture.tabs.last)
    for _ in 0..<2 {
      fixture.owner.store.clearTodayTabs(in: fixture.owner.store.session.selectedSpaceID)
      #expect(await fixture.reaches { fixture.alerts.open.count == 1 })
      #expect(await fixture.reaches { fixture.owner.page.liveTabs == [last] })
      #expect(fixture.runtime.downloads == 1)
      fixture.alerts.open.removeFirst().2(.alertSecondButtonReturn)
      await fixture.settle()
      #expect(fixture.owner.page.liveTabs == [last] && fixture.runtime.downloads == 1)
    }
  }

  /// A new page that waits for a question has a tab, but no live page yet.
  @Test func aTabWithoutAPageDoesNotTakeAnotherPageWithIt() async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    let page = fixture.front
    fixture.owner.store.perform(.open(try #require(URL(string: "http://plain.example/"))))
    fixture.owner.store.dismissCommand()
    await fixture.settle()
    #expect(fixture.front != page && fixture.owner.page.liveTabs == [page])
    fixture.host.perform(.closeTab)
    await fixture.settle()
    #expect(fixture.host.windowCount == 1 && fixture.runtime.ended.isEmpty)
    #expect(fixture.runtime.asked.isEmpty)
  }

  /// The window closes with its last page, as always, also when a tab without a page is left.
  @Test func theLastPageAsksForATabWithoutAPageToo() async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    let (page, store) = (fixture.front, fixture.owner.store)
    store.perform(.open(try #require(URL(string: "http://plain.example/"))))
    store.dismissCommand()
    await fixture.settle()
    let tabs = fixture.tabs
    #expect(tabs.count == 2 && fixture.owner.page.liveTabs == [page])
    fixture.runtime.downloads = 1
    for answer in [NSApplication.ModalResponse.alertSecondButtonReturn, .alertFirstButtonReturn] {
      #expect(fixture.tabs == tabs && fixture.owner.page.liveTabs == [page])
      #expect(fixture.runtime.downloads == 1)
      _ = store.closeOtherTabs(keeping: fixture.front, in: store.session.selectedSpaceID)
      #expect(await fixture.reaches { fixture.alerts.open.count == 1 })
      fixture.alerts.open.removeFirst().2(answer)
      await fixture.settle()
    }
    #expect(await fixture.reaches { fixture.host.ownedWindows.isEmpty })
  }

  /// The window of a page in fullscreen can close by itself and take the question with it.
  @Test func theQuestionIsOnTheWindowThatStays() async throws {
    let fullscreen = PageApart()
    let fixture = try PrivateLeaveFixture(pages: 1, fullscreen: fullscreen)
    defer { fixture.host.detach() }
    fixture.runtime.downloads = 1
    fullscreen.pageWindow = NSWindow()
    let close = try #require(fullscreen.onCloseRequest)
    close()
    #expect(await fixture.reaches { fixture.alerts.open.count == 1 })
    #expect(fixture.alerts.open.first?.1 === fixture.owner.window)
  }

  @Test func aQuitAsksNothing() async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    fixture.runtime.downloads = 1
    fixture.runtime.quits = true
    fixture.close(.redButton)
    fixture.owner.store.closeTab(fixture.front)
    #expect(await fixture.reaches { fixture.runtime.ended.count == 1 })
    await fixture.settle()
    #expect(fixture.runtime.asked.isEmpty && fixture.alerts.open.isEmpty)
    #expect(
      !PrivateDownloadQuestion.alert(running: 1).kept().window
        .preventsApplicationTerminationWhenModal)
  }

  @Test(arguments: [true, false])
  func theAppLearnsHowManyRunBeforeItQuits(answers: Bool) async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    if !answers { fixture.host.downloadQuestion.patience = .milliseconds(50) }
    fixture.runtime.downloads = 2
    fixture.runtime.tellsDownloads = answers
    var counts: [Int] = []
    fixture.host.countDownloads { counts.append($0) }
    #expect(await fixture.reaches { counts == [answers ? 2 : 0] })
    #expect(fixture.runtime.asked == [fixture.owner.contextID])
  }

  @Test func theDeletionOfAProfileAsksNothing() async throws {
    let fixture = try PrivateLeaveFixture(pages: 1)
    defer { fixture.host.detach() }
    fixture.runtime.downloads = 1
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.alerts.open.count == 1 })
    try await fixture.host.closeWindows(sourceProfileID: fixture.owner.sourceProfileID)
    #expect(fixture.host.ownedWindows.isEmpty && fixture.runtime.downloads == 0)
    fixture.alerts.open.removeFirst().2(.alertFirstButtonReturn)
    #expect(fixture.runtime.closedWindows.count == 1)
  }

  @Test func theQuestionNamesNothingAndReturnDoesNotClose() {
    for running in [1, 3] {
      let alert = PrivateDownloadQuestion.alert(running: running).kept()
      #expect(alert.buttons.map(\.keyEquivalent) == ["", "\u{1b}"])
      #expect(!alert.messageText.isEmpty && !alert.informativeText.isEmpty)
    }
  }
}

/// A page in fullscreen in a window of its own.
@MainActor
private final class PageApart: HTMLFullscreenPresenting {
  var onDismiss: (() -> Void)?
  var onPresented: (() -> Void)?
  var onTransitionEnded: (() -> Void)?
  var onPlacementChanged: (() -> Void)?
  var onLeft: (() -> Void)?
  var onCloseRequest: (() -> Void)?
  let transitioning = false
  let restoreFrame: NSRect? = nil
  let fillsBrowserWindow = false
  var pageWindow: NSWindow?
  let pageWindowTabID: UUID? = nil
  func attach(to window: NSWindow) {}
  func detach() {}
  func request(_ active: Bool) {}
}
