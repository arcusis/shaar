// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct JavaScriptDialogTests {
  @Test func dialogTitleIsVoiceOverHeading() {
    #expect(JavaScriptDialogSheet.titleAccessibilityTraits == .isHeader)
  }

  private func openedStore() -> BrowserStore {
    let store = BrowserStore()
    store.perform(.open(URL(string: "https://example.com/dialog")!))
    return store
  }

  private func request(
    _ store: BrowserStore, kind: JavaScriptDialogKind = .prompt, id: String = "request-1"
  )
    throws -> JavaScriptDialogRequest
  {
    let tab = try #require(store.session.selectedSpace.selectedTab)
    return try #require(
      JavaScriptDialogRequest(payload: [
        "schemaVersion": 1,
        "id": id,
        "profileID": store.session.selectedSpace.profileID.uuidString,
        "tabID": tab.id.uuidString,
        "pageURL": tab.url.absoluteString,
        "origin": "https://example.com",
        "dialogType": kind.rawValue,
        "message": "Enter a value",
        "defaultPrompt": "initial",
      ]))
  }

  @Test func parsesAndPresentsDialogForSelectedTab() throws {
    let store = openedStore()
    let request = try request(store)
    #expect(request.kind == .prompt)
    #expect(request.matches(store.session))
    #expect(store.requestJavaScriptDialog(request))
    #expect(store.sheet?.id == request.sheetID)
    #expect(store.sheet?.matches(store.session) == true)
    _ = JavaScriptDialogSheet(request: request, store: store).body
  }

  /// Somebody can be typing when the question comes up, and Return means Leave.
  @Test func leaveTakesNoYesInItsFirstMoment() throws {
    let store = openedStore()
    let request = try request(store, kind: .beforeUnload)
    let shown = ContinuousClock.now
    store.now = { shown }
    var answers: [Bool] = []
    store.onJavaScriptDialogDecision = { _, accepted, _ in answers.append(accepted) }
    #expect(store.requestJavaScriptDialog(request))
    let sheet = JavaScriptDialogSheet(request: request, store: store)
    sheet.resolve(accepted: true)
    #expect(answers.isEmpty && store.sheet?.id == request.sheetID)
    store.now = { shown + .milliseconds(500) }
    sheet.resolve(accepted: true)
    #expect(answers == [true])
  }

  @Test func aWithdrawnLeaveQuestionDoesNotHideTheNextRequest() throws {
    let store = openedStore()
    let first = try request(store, kind: .beforeUnload)
    let next = try request(store, id: "next")
    var checks = 0
    store.mayShowLeaveQuestion = { [unowned store] _ in
      checks += 1
      #expect(store.sheet == nil)
      #expect(store.requestJavaScriptDialog(next))
      store.dismissJavaScriptDialog(first.id)
      return false
    }
    #expect(store.requestJavaScriptDialog(first))
    #expect(checks == 1)
    #expect(store.sheet?.id == next.sheetID)
    #expect(store.presentedConsentID == next.sheetID)
  }

  @Test func beforeUnloadDialogMatchesItsOutgoingTabDuringNavigation() throws {
    let store = openedStore()
    let request = try request(store, kind: .beforeUnload)
    let destination = URL(string: "https://destination.example/next")!
    var session = store.session
    let didUpdate = session.updateTab(request.tabID, url: destination, title: "Next")
    #expect(didUpdate)
    store.session = session
    #expect(request.matches(store.session))

    var decision: (String, Bool, String?)?
    store.onJavaScriptDialogDecision = { decision = ($0, $1, $2) }
    #expect(store.requestJavaScriptDialog(request))
    #expect(store.sheet?.id == request.sheetID)
    store.resolveJavaScriptDialog(request.id, accepted: true, input: nil)
    #expect(decision?.0 == request.id)
    #expect(decision?.1 == true)
  }

  @Test func beforeUnloadDialogStillMatchesWhenClosingChangesTheSelectedTab() throws {
    let store = openedStore()
    let request = try request(store, kind: .beforeUnload)
    store.perform(.open(URL(string: "https://destination.example/next")!))

    #expect(store.session.selectedPage?.tab.id != request.tabID)
    #expect(request.matches(store.session))
    #expect(store.requestJavaScriptDialog(request))
    #expect(store.sheet?.id == request.sheetID)
  }

  @Test func beforeUnloadDialogMatchesItsTabInAnotherSpace() throws {
    let store = openedStore()
    let beforeUnload = try request(store, kind: .beforeUnload)
    let prompt = try request(store)
    #expect(store.createSpace(name: "Other", sharingProfile: nil, tint: .forest))
    #expect(store.session.selectedSpace.profileID != beforeUnload.profileID)

    #expect(beforeUnload.matches(store.session))
    #expect(!prompt.matches(store.session))
    #expect(store.requestJavaScriptDialog(beforeUnload))
    #expect(store.sheet?.id == beforeUnload.sheetID)
  }

  @Test func cancellingBeforeUnloadAllowsAnotherCloseAttempt() throws {
    let store = openedStore()
    let request = try request(store, kind: .beforeUnload)
    var closeAttempts = 0
    store.onCloseTab = { _ in closeAttempts += 1 }

    store.closeTab(request.tabID)
    #expect(closeAttempts == 1)
    #expect(store.requestJavaScriptDialog(request))
    store.resolveJavaScriptDialog(request.id, accepted: false, input: nil)
    store.closeTab(request.tabID)
    #expect(closeAttempts == 2)
  }

  @Test func engineDismissedBeforeUnloadAllowsAnotherCloseAttempt() throws {
    let store = openedStore()
    let request = try request(store, kind: .beforeUnload)
    var closeAttempts = 0
    store.onCloseTab = { _ in closeAttempts += 1 }

    store.closeTab(request.tabID)
    #expect(store.requestJavaScriptDialog(request))
    store.dismissJavaScriptDialog(request.id)
    store.closeTab(request.tabID)
    #expect(closeAttempts == 2)
  }

  @Test func updateSheetInstallHandsTheQuitToTheEngine() throws {
    let store = openedStore()
    var request = try request(store, kind: .beforeUnload)
    request.isUpdateRelaunch = true
    var installs = 0
    var decisions: [Bool] = []
    store.onInstallUpdateAnyway = {
      installs += 1
      return true
    }
    store.onJavaScriptDialogDecision = { _, accepted, _ in decisions.append(accepted) }
    #expect(store.requestJavaScriptDialog(request))
    _ = JavaScriptDialogSheet(request: request, store: store).body

    store.resolveJavaScriptDialog(request.id, accepted: true, input: nil)

    #expect(installs == 1)
    #expect(decisions.isEmpty)
    #expect(store.sheet == nil)
  }

  @Test func updateSheetNotNowStaysOnThePage() throws {
    let store = openedStore()
    var request = try request(store, kind: .beforeUnload)
    request.isUpdateRelaunch = true
    var installs = 0
    var decisions: [Bool] = []
    store.onInstallUpdateAnyway = {
      installs += 1
      return true
    }
    store.onJavaScriptDialogDecision = { _, accepted, _ in decisions.append(accepted) }
    #expect(store.requestJavaScriptDialog(request))

    store.resolveJavaScriptDialog(request.id, accepted: false, input: nil)

    #expect(installs == 0)
    #expect(decisions == [false])
  }

  @Test func onlyTheUpdateSheetSkipsThePagePrompts() throws {
    let store = openedStore()
    let request = try request(store, kind: .beforeUnload)
    var installs = 0
    var decisions: [Bool] = []
    store.onInstallUpdateAnyway = {
      installs += 1
      return true
    }
    store.onJavaScriptDialogDecision = { _, accepted, _ in decisions.append(accepted) }
    #expect(store.requestJavaScriptDialog(request))

    store.resolveJavaScriptDialog(request.id, accepted: true, input: nil)

    #expect(installs == 0)
    #expect(decisions == [true])
  }

  @Test func rejectsMalformedDialogPayload() throws {
    let store = openedStore()
    let request = try request(store)
    let tab = try #require(store.session.selectedSpace.selectedTab)
    let valid: [String: Any] = [
      "schemaVersion": 1, "id": request.id,
      "profileID": request.profileID.uuidString, "tabID": request.tabID.uuidString,
      "pageURL": tab.url.absoluteString, "origin": request.origin,
      "dialogType": request.kind.rawValue, "message": request.message,
      "defaultPrompt": request.defaultPrompt,
    ]
    for (key, value) in [
      ("id", "" as Any), ("pageURL", "file:///tmp/page" as Any),
      ("dialogType", "unknown" as Any), ("message", String(repeating: "a", count: 4097) as Any),
    ] {
      var malformed = valid
      malformed[key] = value
      #expect(JavaScriptDialogRequest(payload: malformed) == nil)
    }
    #expect(tab.id == request.tabID)
  }

  @Test func onlyPresentedCurrentDialogCanResolve() throws {
    let store = openedStore()
    let request = try request(store)
    var decisions: [(String, Bool, String?)] = []
    store.onJavaScriptDialogDecision = { decisions.append(($0, $1, $2)) }
    #expect(store.requestJavaScriptDialog(request))
    store.resolveJavaScriptDialog(request.id, accepted: true, input: "answer")
    #expect(decisions.count == 1)
    #expect(decisions[0].0 == request.id)
    #expect(decisions[0].1)
    #expect(decisions[0].2 == "answer")
    #expect(store.sheet == nil)
  }

  @Test func engineDismissalClosesTheSheetWithoutSendingASecondReply() throws {
    let store = openedStore()
    let request = try request(store, kind: .confirm)
    var replies = 0
    store.onJavaScriptDialogDecision = { _, _, _ in replies += 1 }
    #expect(store.requestJavaScriptDialog(request))
    store.dismissJavaScriptDialog(request.id)
    #expect(store.sheet == nil)
    #expect(replies == 0)
  }

  /// What the engine sends for a page that is no website, and for one with a very long address.
  @Test(arguments: [
    ("file:///Users/someone/draft.html", "file:///"), ("data:text/html,draft", ""),
    ("blob:https://example.com/0c1d", ""), ("about:blank", ""), ("", ""),
    ("chrome-extension://abcdefghijklmnop/page.html", "chrome-extension://abcdefghijklmnop/"),
    ("https://example.com/?" + String(repeating: "a", count: 5000), "https://example.com/"),
  ])
  func everyPageCanAskWhetherToLeave(address: String, origin: String) throws {
    let store = openedStore()
    let tab = try #require(store.session.selectedSpace.selectedTab)
    func payload(_ kind: JavaScriptDialogKind) -> [String: Any] {
      [
        "id": "request-1", "profileID": store.session.selectedSpace.profileID.uuidString,
        "tabID": tab.id.uuidString, "pageURL": address, "origin": origin,
        "dialogType": kind.rawValue, "message": "", "defaultPrompt": "",
      ]
    }
    let request = try #require(JavaScriptDialogRequest(payload: payload(.beforeUnload)))
    #expect(store.requestJavaScriptDialog(request))
    #expect(store.sheet?.id == request.sheetID)
    let host = NSHostingView(rootView: JavaScriptDialogSheet(request: request, store: store))
    #expect(host.fittingSize.height > 0)
    for kind in [JavaScriptDialogKind.alert, .confirm, .prompt] {
      #expect(JavaScriptDialogRequest(payload: payload(kind)) == nil)
      #expect(!JavaScriptDialogRequest.answerWhenUnseen(payload(kind)))
    }
  }

  @Test func formatsOriginsAndRendersAllDialogKinds() throws {
    #expect(
      JavaScriptDialogSheet.formattedOrigin("https://calendar.google.com") == "calendar.google.com")
    #expect(JavaScriptDialogSheet.formattedOrigin("https://example.com:8443") == "example.com:8443")
    #expect(
      JavaScriptDialogSheet.formattedOrigin("http://localhost:3000") == "http://localhost:3000")
    #expect(JavaScriptDialogSheet.formattedOrigin("not-a-url") == "not-a-url")

    let store = openedStore()
    for kind in [JavaScriptDialogKind.alert, .confirm, .prompt, .beforeUnload] {
      let req = try request(store, kind: kind)
      let host = NSHostingView(rootView: JavaScriptDialogSheet(request: req, store: store))
      host.layoutSubtreeIfNeeded()
      #expect(host.fittingSize.width > 0)
    }
  }
}
