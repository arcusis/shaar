// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import ChromiumBridge
import Testing

@testable import ArcusisBrowser

/// A download ends with the app, so quitting asks first.
@Suite(.timeLimit(.minutes(1))) @MainActor
struct QuitQuestionTests {
  @Test(arguments: QuitFixture.Way.allCases)
  func aRunningDownloadKeepsTheAppUntilTheUserAgrees(way: QuitFixture.Way) throws {
    let fixture = try QuitFixture()
    defer { fixture.cleanUp() }
    fixture.report("one", state: "downloading")
    for _ in 0..<2 {
      fixture.quit(way)
      fixture.quit(way)
      #expect(fixture.questions.open.count == 1)
      fixture.questions.answer(.alertSecondButtonReturn)
      #expect(fixture.quits == 0)
    }
    fixture.quit(way)
    fixture.questions.answer(.alertFirstButtonReturn)
    #expect(fixture.quits == 1 && fixture.questions.open.isEmpty)
  }

  @Test(arguments: QuitFixture.Way.allCases)
  func withoutADownloadNothingIsAsked(way: QuitFixture.Way) throws {
    let fixture = try QuitFixture()
    defer { fixture.cleanUp() }
    fixture.quit(way)
    #expect(fixture.quits == 1 && fixture.questions.open.isEmpty)
  }

  @Test(arguments: ["finished", "cancelled", "failed", nil])
  func aDownloadThatEndedDoesNotCount(state: String?) throws {
    let fixture = try QuitFixture()
    defer { fixture.cleanUp() }
    fixture.report("one", state: "downloading")
    if let state {
      fixture.report("one", state: state)
    } else {
      fixture.runtime.onDownloadRemoved?(fixture.profile, "one")
    }
    fixture.quit(.command)
    #expect(fixture.quits == 1)
  }

  /// A question would hold up the whole Mac.
  @Test func macOSLogsOutWithoutAQuestion() throws {
    let fixture = try QuitFixture()
    defer { fixture.cleanUp() }
    fixture.report("one", state: "downloading")
    fixture.quit(.command)
    #expect(fixture.questions.open.count == 1)
    fixture.host.handleQuit(fixture.event(reason: Int(kAELogOut)), reply: .null())
    #expect(fixture.quits == 1 && fixture.questions.closed == 1)
    fixture.questions.answer(.alertFirstButtonReturn)
    #expect(fixture.quits == 1)
  }

  @Test func anUpdateThatTheUserStartedAsksNothing() throws {
    let fixture = try QuitFixture()
    defer { fixture.cleanUp() }
    fixture.report("one", state: "downloading")
    fixture.host.prepareForUpdateRelaunch()
    fixture.quit(.dock)
    #expect(fixture.quits == 1 && fixture.questions.open.isEmpty)
  }

  /// The user agreed already, and now the pages ask.
  @Test func aQuitThatRunsAsksNoSecondTime() throws {
    let fixture = try QuitFixture()
    defer { fixture.cleanUp() }
    fixture.report("one", state: "downloading")
    fixture.runtime.isQuittingNow = true
    fixture.quit(.dock)
    #expect(fixture.quits == 1 && fixture.questions.open.isEmpty)
  }

  /// AppKit installs a handler of its own after the engine is ready, and the last one gets the event.
  @Test(arguments: [0, 1])
  func theDockSendsItsEventToTheHost(downloads: Int) throws {
    let fixture = try QuitFixture()
    defer { fixture.cleanUp() }
    if downloads == 1 { fixture.report("one", state: "downloading") }
    let application = NSApplication.shared
    fixture.host.installApplicationDelegate(on: application)
    let appKit = OtherQuitHandler()
    appKit.install()
    application.delegate?.applicationWillFinishLaunching?(
      Notification(name: NSApplication.willFinishLaunchingNotification))
    var reply = AppleEvent()
    defer { AEDisposeDesc(&reply) }
    let status = NSAppleEventManager.shared().dispatchRawAppleEvent(
      try #require(fixture.event().aeDesc), withRawReply: &reply,
      handlerRefCon: Unmanaged.passUnretained(fixture.host).toOpaque())
    #expect(status == noErr)
    #expect(fixture.quits == 1 - downloads && fixture.questions.open.count == downloads)
    #expect(appKit.quits == 0)
  }

  @Test func theSettingAsksOnceAlsoWithADownload() {
    let questions = Questions()
    let question = questions.question
    var quits = 0
    for running in [0, 2] {
      question.whenUserAgrees(always: true, count: { $0(running) }, quit: { quits += 1 })
      #expect(questions.open.count == 1)
      questions.answer(.alertFirstButtonReturn)
    }
    #expect(quits == 2 && questions.open.isEmpty)
  }

  @Test func onlyADownloadTakesReturnAwayFromQuit() {
    #expect(QuitQuestion.alert(running: 0).kept().buttons.map(\.keyEquivalent) == ["\r", "\u{1b}"])
    for running in [1, 3] {
      let alert = QuitQuestion.alert(running: running).kept()
      #expect(alert.buttons.map(\.keyEquivalent) == ["", "\u{1b}"])
      #expect(!alert.messageText.isEmpty && !alert.informativeText.isEmpty)
    }
  }

  /// Laid out, but never shown.
  @Test(arguments: [false, true], [false, true])
  func theButtonThatGoesOnStandsWhereTheLanguageEnds(
    isRightToLeft: Bool, losesSomething: Bool
  ) throws {
    let alert = NSAlert.question(
      "Title", "Text", button: "Quit", losesSomething: losesSomething,
      isRightToLeft: isRightToLeft
    ).kept()
    if !isRightToLeft { alert.layout() }
    alert.window.layoutIfNeeded()
    try #require(alert.buttons.count == 2)
    let (goOn, cancel) = (alert.buttons[0], alert.buttons[1])
    #expect(goOn.title == "Quit")
    #expect(goOn.keyEquivalent == (losesSomething ? "" : "\r"))
    #expect(goOn.hasDestructiveAction == losesSomething)
    #expect(cancel.keyEquivalent == "\u{1b}")
    let (first, second) = (
      goOn.convert(goOn.bounds, to: nil), cancel.convert(cancel.bounds, to: nil)
    )
    let places = "Quit at \(first), Cancel at \(second)"
    #expect(first.minY == second.minY, "\(places)")
    #expect(isRightToLeft ? first.maxX < second.minX : second.maxX < first.minX, "\(places)")
  }

  /// macOS decides where the symbol stands. In Hebrew it is the same place, seen from the right.
  @Test func symbolAndTextsAreMirrored() throws {
    func parts(isRightToLeft: Bool) throws -> (width: CGFloat, symbol: NSRect, texts: [NSTextField])
    {
      let alert = NSAlert.question(
        "Title", "Text", button: "Quit", losesSomething: true, isRightToLeft: isRightToLeft
      ).kept()
      if !isRightToLeft { alert.layout() }
      alert.window.layoutIfNeeded()
      let content = try #require(alert.window.contentView)
      let symbol = try #require(content.subviews.first { $0 is NSImageView })
      return (
        content.bounds.width, symbol.frame, content.subviews.compactMap { $0 as? NSTextField }
      )
    }
    let (english, hebrew) = (try parts(isRightToLeft: false), try parts(isRightToLeft: true))
    #expect(hebrew.width == english.width)
    #expect(abs(hebrew.symbol.minX - (english.width - english.symbol.maxX)) < 1)
    #expect(hebrew.symbol.minY == english.symbol.minY)
    #expect(hebrew.texts.map(\.stringValue) == ["Title", "Text"])
    for (text, mirrored) in zip(english.texts, hebrew.texts) {
      let (place, seen) = (try letters(of: text), try letters(of: mirrored))
      #expect(abs(seen.lowerBound - (text.bounds.width - place.upperBound)) < 4)
    }
  }

  /// macOS 26 gives the texts of an alert this alignment. It wins over the one of their field.
  @Test func textAtTheLeftMovesToTheRight() throws {
    for alignment in [NSTextAlignment.left, .natural] {
      let field = NSTextField(labelWithAttributedString: text("Text", alignment))
      field.frame = NSRect(x: 0, y: 0, width: 200, height: 18)
      #expect(try letters(of: field).upperBound < 100)
      field.attributedStringValue = NSAlert.fromTheRight(field.attributedStringValue)
      #expect(try letters(of: field).lowerBound > 100)
      #expect(field.stringValue == "Text")
    }
    #expect(NSAlert.fromTheRight(text("Text", .center)) == text("Text", .center))
  }

  private func text(_ string: String, _ alignment: NSTextAlignment) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    return NSAttributedString(string: string, attributes: [.paragraphStyle: style])
  }

  /// Where the letters are drawn, from the left edge of the field.
  private func letters(of field: NSTextField) throws -> ClosedRange<CGFloat> {
    let picture = try #require(field.bitmapImageRepForCachingDisplay(in: field.bounds))
    field.cacheDisplay(in: field.bounds, to: picture)
    let columns = (0..<picture.pixelsWide).filter { x in
      (0..<picture.pixelsHigh).contains {
        (picture.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.3
      }
    }
    let scale = field.bounds.width / CGFloat(picture.pixelsWide)
    let (first, last) = (try #require(columns.first), try #require(columns.last))
    return CGFloat(first) * scale...CGFloat(last + 1) * scale
  }
}

@Suite @MainActor
struct RunningDownloadsTests {
  private let first = UUID()
  private let second = UUID()

  private func row(_ id: String, _ state: String) -> [String: Any] { ["id": id, "state": state] }

  @Test func eachDownloadCountsOnceUntilItEnds() {
    var running = RunningDownloads()
    for _ in 0..<2 { running.changed(row("a", "downloading"), profile: first.uuidString) }
    running.changed(row("b", "downloading"), profile: second.uuidString)
    #expect(running.count(in: [first, second]) == 2)
    #expect(running.count(in: [second]) == 1, "The first profile was deleted")
    running.changed(row("a", "finished"), profile: first.uuidString)
    running.removed("b", profile: second.uuidString)
    #expect(running.count(in: [first, second]) == 0)
  }

  @Test func theListOfAProfileReplacesWhatWasKnown() {
    var running = RunningDownloads()
    running.changed(row("a", "downloading"), profile: first.uuidString)
    running.changed(row("b", "downloading"), profile: second.uuidString)
    running.restored(
      [row("c", "downloading"), row("d", "cancelled")], profile: first.uuidString)
    #expect(running.count(in: [first]) == 1)
    running.removed("a", profile: first.uuidString)
    #expect(running.count(in: [first, second]) == 2)
  }
}

@MainActor
private final class Questions {
  private(set) var open: [(NSAlert, QuitQuestion.Answer)] = []
  private(set) var closed = 0
  private(set) lazy var question = QuitQuestion(
    ask: { [weak self] in self?.open.append(($0.kept(), $1)) },
    close: { [weak self] _ in self?.closed += 1 })

  func answer(_ response: NSApplication.ModalResponse) {
    open.removeFirst().1(response)
  }
}

@MainActor
struct QuitFixture {
  enum Way: CaseIterable { case command, dock }

  private let root = FileManager.default.temporaryDirectory.appending(path: "quit-ask-\(UUID())")
  fileprivate let runtime = QuitRuntime()
  fileprivate let questions = Questions()
  let host: NativeBrowserHost
  let profile: String

  init() throws {
    _ = NSApplication.shared
    let workspace = try BrowserWorkspaceStore(
      file: WorkspaceFile(
        url: root.appending(path: "workspace.json"),
        legacySessionURL: root.appending(path: "session.json")),
      initialSession: .fresh())
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: workspace,
      presentation: .visible, usesPrimaryWindow: false, keyWindow: { nil })
    host.quitQuestion = questions.question
    host.terminate = { [runtime] in runtime.quits += 1 }
    profile = try #require(workspace.workspace.catalog.profiles.first).id.uuidString
  }

  var quits: Int { runtime.quits }

  func report(_ id: String, state: String) {
    runtime.onDownloadChanged?(profile, ["id": id, "state": state])
  }

  func quit(_ way: Way) {
    switch way {
    case .command: host.perform(.quit)
    case .dock: host.handleQuit(event(), reply: .null())
    }
  }

  func event(reason: Int? = nil) -> NSAppleEventDescriptor {
    let event = NSAppleEventDescriptor(
      eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
      targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
      transactionID: AETransactionID(kAnyTransactionID))
    if let reason {
      event.setAttribute(
        NSAppleEventDescriptor(enumCode: OSType(reason)), forKeyword: AEKeyword(kAEQuitReason))
    }
    return event
  }

  func cleanUp() {
    host.detach()
    try? FileManager.default.removeItem(at: root)
  }
}

private final class OtherQuitHandler: NSObject {
  private(set) var quits = 0

  func install() {
    NSAppleEventManager.shared().setEventHandler(
      self, andSelector: #selector(quit(_:reply:)),
      forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
  }

  @objc private func quit(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
    quits += 1
  }
}

private final class QuitRuntime: ARCChromiumRuntime, @unchecked Sendable {
  var quits = 0
  nonisolated(unsafe) var isQuittingNow = false
  override var isQuitting: Bool { isQuittingNow }
  override func quit() { quits += 1 }
}
