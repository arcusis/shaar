// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Testing

@testable import ArcusisBrowser

/// Pages of a private window ask whether to leave them. The windows are never on screen.
@Suite(.timeLimit(.minutes(1))) @MainActor
struct PrivateLeaveQuestionTests {
  enum Way: CaseIterable { case command, redButton }

  @Test(arguments: [
    "https://page.example/", "file:///tmp/draft.html",
    "https://page.example/" + String(repeating: "a", count: 4096),
  ])
  func commandWAsksThePageAndStayKeepsIt(address: String) async throws {
    let fixture = try Fixture(pages: 1)
    defer { fixture.host.detach() }
    fixture.runtime.pageAddress = address
    let page = fixture.front
    fixture.runtime.asking = [page]
    for leave in [false, false, true] {
      fixture.host.perform(.closeTab)
      #expect(await fixture.reaches { fixture.question == page })
      #expect(fixture.runtime.ended.isEmpty)
      fixture.answer(leave: leave)
    }
    #expect(fixture.runtime.replies == [false, false, true])
    #expect(await fixture.reaches { fixture.runtime.ended == [page] })
    #expect(await fixture.reaches { fixture.runtime.closedWindows == [fixture.owner.windowID] })
  }

  @Test(arguments: Way.allCases)
  func aWindowWithoutQuestionsCloses(way: Way) async throws {
    let fixture = try Fixture(pages: 3)
    defer { fixture.host.detach() }
    fixture.close(way)
    #expect(await fixture.reaches { fixture.runtime.closedWindows == [fixture.owner.windowID] })
    #expect(fixture.runtime.pagesAtClose == 0)
  }

  @Test(arguments: Way.allCases)
  func whenThePageInFrontStaysNothingEnds(way: Way) async throws {
    let fixture = try Fixture(pages: 3)
    defer { fixture.host.detach() }
    let front = fixture.front
    fixture.runtime.asking = [front]
    fixture.close(way)
    #expect(await fixture.reaches { fixture.question == front })
    fixture.answer(leave: false)
    await fixture.settle()
    #expect(fixture.runtime.ended.isEmpty)
    #expect(fixture.runtime.closedWindows.isEmpty)
    fixture.close(way)
    #expect(await fixture.reaches { fixture.question == front })
    fixture.answer(leave: true)
    #expect(await fixture.reaches { fixture.runtime.closedWindows == [fixture.owner.windowID] })
  }

  @Test func aPageBehindComesToTheFrontAndTheOthersOpenAgain() async throws {
    let fixture = try Fixture(pages: 3)
    defer { fixture.host.detach() }
    let (behind, tabs) = (fixture.tabs[0], fixture.tabs)
    fixture.runtime.asking = [behind]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.question == behind })
    #expect(fixture.front == behind)
    // The pages behind are told one after the other, in any order, until one of them asks.
    #expect(await fixture.reaches { fixture.runtime.ended.contains(tabs[2]) })
    #expect(!fixture.runtime.ended.contains(behind))
    // The engine makes another page active whenever one ends.
    fixture.owner.page.tabSelected(tabs[1])
    #expect(fixture.front == behind)
    fixture.answer(leave: false)
    #expect(await fixture.reaches { fixture.owner.page.liveTabs == Set(tabs) })
    #expect(fixture.tabs == tabs)
    #expect(fixture.owner.page.pendingHTTP == nil)
    #expect(fixture.runtime.closedWindows.isEmpty)
  }

  @Test func thePageThatAsksComesBackToItsPlaceWhenItIsSelected() async throws {
    let fixture = try Fixture(pages: 1)
    defer { fixture.host.detach() }
    let front = fixture.front
    let page = NSView()
    fixture.runtime.views = [front.uuidString: page]
    fixture.runtime.asking = [front]
    #expect(await fixture.reaches { fixture.isInWindow(page) })
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.question == front })
    // The window draws again when the question opens. After that nothing else puts the page back.
    await fixture.settle()
    #expect(fixture.isInWindow(page))
    await fixture.settle()
    // The engine takes a page that it selects into a view of its own.
    page.removeFromSuperview()
    fixture.owner.page.tabSelected(front)
    #expect(await fixture.reaches { fixture.isInWindow(page) })
  }

  @Test func aWindowThatTheEngineKeepsHasItsPages() async throws {
    let fixture = try Fixture(pages: 2)
    defer { fixture.host.detach() }
    fixture.runtime.closesWindows = false
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.runtime.closedWindows.count == 1 })
    #expect(await fixture.reaches { fixture.owner.page.liveTabs == Set(fixture.tabs) })
  }

  @Test func aQuestionDuringAQuitBringsItsWindowForward() async throws {
    let fixture = try Fixture(pages: 1)
    defer { fixture.host.detach() }
    fixture.runtime.ask(fixture.front.uuidString)
    #expect(await fixture.reaches { fixture.question == fixture.front })
    #expect(fixture.shown.windows.isEmpty)
    fixture.answer(leave: false)

    fixture.runtime.quits = true
    fixture.runtime.ask(fixture.front.uuidString)
    #expect(await fixture.reaches { fixture.question == fixture.front })
    #expect(fixture.shown.windows == [fixture.owner.window])
    fixture.answer(leave: true)
    #expect(fixture.runtime.replies == [false, true])
  }

  /// The question names only the site, so the user has to see which page asks.
  @Test func theQuestionOfAQuitBringsItsPageToTheFront() async throws {
    let fixture = try Fixture(pages: 2)
    defer { fixture.host.detach() }
    let behind = fixture.tabs[0]
    #expect(fixture.front != behind)
    fixture.runtime.quits = true
    fixture.runtime.ask(behind.uuidString)
    #expect(await fixture.reaches { fixture.question == behind })
    #expect(fixture.front == behind && fixture.runtime.selected.last == behind.uuidString)
    #expect(fixture.shown.windows == [fixture.owner.window])

    fixture.answer(leave: false)
    fixture.runtime.quits = false
    fixture.host.quitCancelled()
    await fixture.settle()
    #expect(fixture.front == behind)
  }

  /// Nobody could close a page that stays unseen, and Shaar could not quit. An ordinary window
  /// answers the same.
  @Test func aQuestionWithoutItsWindowOrPageLetsThePageLeave() async throws {
    let fixture = try Fixture(pages: 1)
    let ask = try #require(fixture.runtime.onPrivateLeaveQuestion)
    let page = fixture.front.uuidString
    let request = fixture.runtime.request(id: "1", tabID: page)
    ask(fixture.owner.contextID, UUID().uuidString, page, request)
    ask(fixture.owner.contextID, fixture.owner.windowID, UUID().uuidString, request)
    fixture.host.detach()
    ask(fixture.owner.contextID, fixture.owner.windowID, page, request)
    #expect(fixture.runtime.replies == [true, true, true])
    #expect(fixture.question == nil)
  }

  @Test(arguments: [false, true])
  func onlyExplicitConfirmationClosesASilentPrivateWindow(close: Bool) async throws {
    let fixture = try Fixture(pages: 2)
    defer { fixture.host.detach() }
    fixture.owner.page.windowClosePatience = .milliseconds(100)
    var confirm: ((NSApplication.ModalResponse) -> Void)?
    fixture.owner.page.windowClose.ask = { _, _, answer in confirm = answer }
    fixture.runtime.silent = Set(fixture.tabs)
    fixture.close(.redButton)
    let window = try #require(fixture.owner.window as? UnseenPrivateWindow)
    #expect(await fixture.reaches { confirm != nil })
    #expect(!window.isGone)
    confirm?(close ? .alertFirstButtonReturn : .alertSecondButtonReturn)
    if close {
      #expect(await fixture.reaches { window.isGone })
      #expect(fixture.runtime.cancelled == [fixture.owner.contextID])
    } else {
      await fixture.settle()
      #expect(!window.isGone)
      #expect(fixture.owner.page.windowClose.close == nil)
      #expect(fixture.runtime.cancelled.isEmpty)
    }
  }

  @Test func aCancelledQuitOpensThePagesAgain() async throws {
    let fixture = try Fixture(pages: 2)
    defer { fixture.host.detach() }
    let front = fixture.front
    fixture.runtime.asking = [front]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.question == front })
    fixture.runtime.quits = true
    fixture.answer(leave: true)
    #expect(await fixture.reaches { fixture.runtime.ended == [front] })
    fixture.runtime.quits = false
    fixture.host.quitCancelled()
    #expect(await fixture.reaches { fixture.owner.page.liveTabs == Set(fixture.tabs) })
    #expect(fixture.runtime.closedWindows.isEmpty)
  }

  @Test func theProfileOfAWindowIsDeletedWithoutAQuestion() async throws {
    let fixture = try Fixture(pages: 3)
    defer { fixture.host.detach() }
    let front = fixture.front
    fixture.runtime.asking = Set(fixture.tabs)
    fixture.host.perform(.closeTab)
    #expect(await fixture.reaches { fixture.question == front })
    try await fixture.host.closeWindows(sourceProfileID: UUID().uuidString)
    #expect(fixture.question == front)
    try await fixture.host.closeWindows(sourceProfileID: fixture.owner.sourceProfileID)
    #expect(fixture.question == nil)
    #expect(!fixture.runtime.replies.contains(false))
    #expect(fixture.runtime.pagesAtClose == 0)
    #expect(fixture.host.ownedWindows.isEmpty)
  }

  @Test func concurrentClosesCancelDownloadsOnceAfterBothWindowsEnd() async throws {
    let fixture = try Fixture(pages: 1)
    defer { fixture.host.detach() }
    try fixture.host.openWindow()
    let owners = fixture.host.ownedWindows
    try #require(owners.count == 2)
    fixture.runtime.downloads = 1
    fixture.runtime.holdsWindowClosures = true
    let context = fixture.owner.contextID

    let closing = Task {
      try await fixture.host.closeWindows(sourceProfileID: fixture.owner.sourceProfileID)
    }
    try #require(await fixture.reaches { fixture.runtime.closedWindows.count == 2 })
    #expect(fixture.runtime.cancelled.isEmpty)
    fixture.runtime.onPrivateWindowClosed?(context, owners[1].windowID)
    #expect(fixture.runtime.cancelled.isEmpty)
    fixture.runtime.onPrivateWindowClosed?(context, owners[0].windowID)
    try await closing.value
    #expect(fixture.runtime.cancelled == [context])
    #expect(fixture.runtime.downloads == 0)
  }

  @Test func aPageThatHangsDoesNotHoldTheDeletionOfItsProfile() async throws {
    let fixture = try Fixture(pages: 2)
    defer { fixture.host.detach() }
    fixture.host.deletionPatience = .milliseconds(100)
    fixture.runtime.silent = Set(fixture.tabs)
    try await fixture.host.closeWindows(sourceProfileID: fixture.owner.sourceProfileID)
    #expect(fixture.host.ownedWindows.isEmpty)
    #expect(fixture.runtime.cancelled == [fixture.owner.contextID])
  }

  @Test func theEngineCanEndTheQuestion() async throws {
    let fixture = try Fixture(pages: 1)
    defer { fixture.host.detach() }
    fixture.runtime.asking = [fixture.front]
    fixture.close(.command)
    #expect(await fixture.reaches { fixture.question == fixture.front })
    let id = try #require(fixture.owner.store.leaveQuestions.first?.id)
    fixture.runtime.onPrivateLeaveQuestionDismissed?(
      fixture.owner.contextID, fixture.owner.windowID, id)
    #expect(fixture.question == nil)
    #expect(fixture.owner.page.windowClose.close == nil)
  }
}

private typealias Fixture = PrivateLeaveFixture

@MainActor
final class PrivateLeaveFixture {
  final class Shown { var windows: [NSWindow] = [] }
  /// The questions about downloads, which never come on screen.
  final class Alerts { var open: [(NSAlert, NSWindow, (NSApplication.ModalResponse) -> Void)] = [] }

  let runtime = AskingPrivateRuntime()
  let shown = Shown()
  let alerts = Alerts()
  let host: PrivateBrowserHost
  let owner: PrivateBrowserHost.Owner

  init(pages: Int, fullscreen: (any HTMLFullscreenPresenting)? = nil) throws {
    _ = NSApplication.shared
    let source = UUID().uuidString
    let front = Shown()
    host = PrivateBrowserHost(
      runtime: runtime, presentsWindows: true, keyWindow: { front.windows.first },
      bringForward: { [shown] in shown.windows.append($0) }, floatingWindowIsInUse: { true },
      fullscreen: { _ in fullscreen ?? HTMLFullscreenPresentation() },
      downloadQuestion: PrivateDownloadQuestion(runtime: runtime) { [alerts] in
        alerts.open.append(($0.kept(), $1, $2))
      },
      sourceProfileID: { source })
    host.downloadQuestion.patience = .seconds(3600)
    host.installCallbacks()
    try host.openWindow()
    owner = try #require(host.ownedWindows.first)
    front.windows = [owner.window]
    // Only the tests about these times may reach them, however slow the Mac is.
    owner.page.windowClosePatience = .seconds(3600)
    host.deletionPatience = .seconds(3600)
    for number in 1..<max(pages, 1) {
      let opened = runtime.onPrivateTabOpened?(
        owner.contextID, owner.windowID, UUID().uuidString, "http://page\(number).example/", nil,
        true)
      #expect(opened == true)
    }
    runtime.pages.formUnion(tabs)
    #expect(tabs.count == pages)
  }

  var front: UUID { owner.store.session.selectedPage!.tab.id }
  var tabs: [UUID] { owner.store.session.selectedSpace.tabs.map(\.id) }

  /// The page whose question is on screen.
  var question: UUID? {
    guard case .javascriptDialog(let dialog) = owner.store.sheet else { return nil }
    return dialog.tabID
  }

  func isInWindow(_ page: NSView) -> Bool {
    owner.window.contentView?.layoutSubtreeIfNeeded()
    return page.window === owner.window && !page.isHiddenOrHasHiddenAncestor
  }

  func close(_ way: PrivateLeaveQuestionTests.Way) {
    switch way {
    case .command: host.perform(.closeWindow)
    case .redButton: owner.window.pressRedButton()
    }
  }

  func answer(leave: Bool) {
    guard case .javascriptDialog(let dialog) = owner.store.sheet else { return }
    owner.store.resolveJavaScriptDialog(dialog.id, accepted: leave, input: nil)
  }

  /// Whether the state is reached. Counts looks and not time: other tests can hold the main thread
  /// for a long time, and nothing here goes on meanwhile.
  func reaches(_ state: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<2_000 {
      if state() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return state()
  }

  func settle() async { try? await Task.sleep(for: .milliseconds(150)) }
}

final class UnseenPrivateWindow: NSWindow {
  override func makeKeyAndOrderFront(_ sender: Any?) {}
  override func orderFront(_ sender: Any?) {}
  /// The tests read the question from the store. A sheet would come on screen.
  override func beginSheet(
    _ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)?
  ) {}
  private(set) var isGone = false
  var onClose: () -> Void = {}
  override func close() {
    isGone = true
    super.close()
    onClose()
  }
}

/// Ends a page as the engine does: at once, or after its question was answered with Leave.
final class AskingPrivateRuntime: ARCChromiumRuntime, @unchecked Sendable {
  var windows: [String: NSWindow] = [:]
  var contextID = ""
  var windowID = ""
  private var windowsOfTabs: [String: String] = [:]
  var profileID = ""
  var pages: Set<UUID> = []
  var asking: Set<UUID> = []
  var silent: Set<UUID> = []
  var ended: [UUID] = []
  var replies: [Bool] = []
  var closedWindows: [String] = []
  var pagesAtClose: Int?
  var closesWindows = true
  var holdsWindowClosures = false
  var downloads = 0
  var tellsDownloads = true
  var asked: [String] = []
  var cancelled: [String] = []
  /// How many pages lived when the downloads were ended.
  var pagesAtCancel: [Int] = []
  var views: [String: NSView] = [:]
  var selected: [String] = []
  nonisolated(unsafe) var quits = false
  private var questions: [String: String] = [:]

  override var isQuitting: Bool { quits }

  override func createPrivateContextID(
    _ contextID: String, sourceProfileID: String,
    completion: @escaping @MainActor @Sendable (Bool, Error?) -> Void
  ) {
    self.contextID = contextID
    profileID = sourceProfileID
    MainActor.assumeIsolated { completion(true, nil) }
  }

  override func createPrivateWindowID(
    _ windowID: String, contextID: String, tabID: String, url: String
  ) throws {
    self.windowID = windowID
    windowsOfTabs[tabID] = windowID
    if let id = UUID(uuidString: tabID) { pages.insert(id) }
    MainActor.assumeIsolated {
      let window = UnseenPrivateWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.onClose = { [weak self] in self?.onPrivateWindowClosed?(contextID, windowID) }
      windows[windowID] = window
    }
  }

  override func window(forPrivateWindowID windowID: String, contextID: String) -> NSWindow? {
    windows[windowID]
  }

  override func hostView(forPrivateWindowID windowID: String, contextID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }

  override func openPrivateTabID(
    _ tabID: String, windowID: String, contextID: String, url: String
  ) throws {
    if let id = UUID(uuidString: tabID) { pages.insert(id) }
  }

  override func selectPrivateTabID(_ tabID: String, windowID: String, contextID: String) -> Bool {
    selected.append(tabID)
    return true
  }

  override func view(forPrivateTabID tabID: String, windowID: String, contextID: String) -> NSView?
  {
    views[tabID]
  }

  override func closePrivateTabID(
    _ tabID: String, windowID: String, contextID: String,
    completion: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    guard let id = UUID(uuidString: tabID), !silent.contains(id),
      !questions.values.contains(tabID)
    else { return }
    if asking.contains(id) { ask(tabID) } else { end(id) }
  }

  override func closePrivateWindowID(
    _ windowID: String, contextID: String,
    completion: @escaping @MainActor @Sendable (Bool) -> Void
  ) {
    closedWindows.append(windowID)
    pagesAtClose = pages.count
    if holdsWindowClosures { return }
    let closes = closesWindows
    DispatchQueue.main.async { [self] in
      if closes { onPrivateWindowClosed?(contextID, windowID) }
      completion(closes)
    }
  }

  /// The empty page of a window that is laid out asks for this.
  override func privatePrivacyStatus(
    forContextID contextID: String,
    completion: @escaping @MainActor @Sendable ([AnyHashable: Any]) -> Void
  ) {
    MainActor.assumeIsolated { completion([:]) }
  }

  override func countDownloads(
    inPrivateContextID contextID: String,
    completion: @escaping @MainActor @Sendable (Int) -> Void
  ) {
    asked.append(contextID)
    let running = downloads
    if tellsDownloads { DispatchQueue.main.async { completion(running) } }
  }

  override func cancelDownloads(inPrivateContextID contextID: String) {
    cancelled.append(contextID)
    pagesAtCancel.append(pages.count)
    downloads = 0
  }

  override func releasePrivateContextID(_ contextID: String) -> Bool { true }

  var pageAddress = "https://page.example/"

  func request(id: String, tabID: String) -> [String: Any] {
    [
      "schemaVersion": 1, "id": id, "windowID": windowID, "profileID": profileID, "tabID": tabID,
      "pageURL": pageAddress, "origin": "https://page.example",
      "dialogType": "beforeUnload", "message": "", "defaultPrompt": "",
    ]
  }

  func ask(_ tabID: String) {
    let question = UUID().uuidString
    questions[question] = tabID
    DispatchQueue.main.async { [self] in
      guard let id = UUID(uuidString: tabID), pages.contains(id) else { return }
      onPrivateLeaveQuestion?(contextID, windowID, tabID, request(id: question, tabID: tabID))
    }
  }

  override func resolveJavaScriptDialogRequestID(
    _ requestID: String, accepted: Bool, input: String?
  ) {
    replies.append(accepted)
    guard let tabID = questions.removeValue(forKey: requestID), accepted,
      let id = UUID(uuidString: tabID)
    else { return }
    end(id)
  }

  func end(_ id: UUID) {
    DispatchQueue.main.async { [self] in
      guard pages.remove(id) != nil else { return }
      ended.append(id)
      onPrivateTabClosed?(
        contextID, windowsOfTabs[id.uuidString] ?? windowID, id.uuidString)
    }
  }
}
