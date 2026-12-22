// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation

/// What a window remembers about the engine of one tab.
struct TabEngineState {
  /// An address that opens as soon as Chromium has closed the page, in the engine it needs.
  struct Move {
    let address: URL
    let earlier: URL?
  }

  var visit = ChromiumVisit()
  /// The page the tab showed in the other engine. Back returns to it, and older ones are lost.
  var earlier: URL?
  /// Whether the Chromium page has a page of its own to go back to.
  var pageCanGoBack = false
  /// A WebKit page led to a plain http address. Chromium may turn that into https, which must not
  /// move the tab back, or two engines could send it back and forth.
  var staysInChromium = false
  var move: Move?
  /// The question "Leave this page?" that Chromium asks before the move.
  var leaveDialogID: String?
}

/// Tells the user once per service that its pages run in WebKit.
struct PageEngineNotice: Equatable {
  let profileID: UUID
  /// The page that opened in WebKit. "Use Chromium for This Site" applies to it.
  let address: URL
  var isAnnounced = false
}

/// Chooses the engine of a tab, and moves a tab to the other engine without losing its place.
extension BrowserEngine {
  /// The engine for an address that Shaar opens.
  func pageEngine(for address: URL, profileID: UUID) -> PageEngine {
    pageEngineRules(for: profileID).engine(for: address)
  }

  private func pageEngineRules(for profileID: UUID) -> PageEngineRules {
    guard webKitTabs.isEnabled, let preferences = store?.preferences else {
      return PageEngineRules(usesList: false)
    }
    return preferences.pageEngineRules(for: profileID)
  }

  // MARK: Addresses that Shaar opens

  /// Opens a saved, restored or new tab in WebKit when its address belongs there.
  func openInWebKitIfNeeded(_ tab: BrowserTab, profileID: UUID) -> Bool {
    guard pageEngine(for: tab.url, profileID: profileID) == .webKit,
      webKitTabs.open(tab.id, profileID: profileID, address: tab.url)
    else {
      tabEngines[tab.id, default: .init()].visit.shaarOpensAddress()
      return false
    }
    tabsRestartingRenderer.remove(tab.id)
    clearTabNotice(for: tab.id)
    showEngineNotice(for: tab.id, profileID: profileID, address: tab.url)
    return true
  }

  /// Opens an address in a tab that WebKit has or needs. False leaves it to the Chromium page.
  func navigateOutsideChromium(_ id: UUID, to address: URL) -> Bool {
    let page = store?.session.page(forTabID: id)?.tab.url
    let earlier = page.flatMap { NavigationInput.isWebURL($0) ? $0 : nil }
    return navigateOutsideChromium(id, to: address, earlier: earlier)
  }

  private func navigateOutsideChromium(_ id: UUID, to address: URL, earlier: URL?) -> Bool {
    guard !isClosed, let profileID = store?.session.profileID(forTabID: id) else { return false }
    let engine = pageEngine(for: address, profileID: profileID)
    if let page = webKitTabs.page(id) {
      if engine == .webKit {
        page.load(address)
      } else {
        moveToChromium(id, address: address, earlier: earlier)
      }
      return true
    }
    // A page that is already closing cannot load anything, so it is replaced in any case.
    let isClosing = tabEngines[id]?.move != nil
    guard isClosing || engine == .webKit, liveTabs.contains(id) else {
      tabEngines[id, default: .init()].staysInChromium = false
      tabEngines[id]?.visit.shaarOpensAddress()
      return false
    }
    leaveChromium(id, address: address, earlier: earlier)
    return true
  }

  // MARK: Changing the engine

  /// Closes the Chromium page and keeps the tab. The page may first ask whether to leave it.
  private func leaveChromium(_ id: UUID, address: URL, earlier: URL?) {
    tabEngines[id, default: .init()].move = .init(address: address, earlier: earlier)
    if lastActivatedTabID == id { lastActivatedTabID = nil }
    tabsRestartingRenderer.insert(id)
    runtime.closeTabID(id.uuidString)
  }

  /// Opens the tab again once its Chromium page has closed. False when no move waits for it.
  func openAfterChromiumClosed(_ id: UUID) -> Bool {
    guard let move = tabEngines[id]?.move else { return false }
    tabEngines[id]?.move = nil
    tabEngines[id]?.earlier = move.earlier
    tabsRestartingRenderer.remove(id)
    store?.nativeTabChanged(id, url: move.address, title: "")
    Task { [weak self] in self?.reconcile() }
    return true
  }

  /// The user keeps the Chromium page or closes the tab.
  func cancelMove(_ id: UUID) {
    guard tabEngines[id]?.move != nil else { return }
    tabEngines[id]?.move = nil
    tabEngines[id]?.leaveDialogID = nil
    tabsRestartingRenderer.remove(id)
  }

  func leaveDialogAnswered(_ dialogID: String, accepted: Bool) {
    guard let id = tabEngines.first(where: { $0.value.leaveDialogID == dialogID })?.key else {
      return
    }
    tabEngines[id]?.leaveDialogID = nil
    if !accepted { cancelMove(id) }
  }

  private func moveToChromium(_ id: UUID, address: URL, earlier: URL?) {
    webKitTabs.close(id)
    tabEngines[id] = TabEngineState(earlier: earlier)
    store?.nativeTabChanged(id, url: address, title: "")
    reconcile()
  }

  /// Gives the tab to Chromium when its WebKit page leads to an address that only Chromium opens.
  /// The address opens there like a typed one, without anything that a form sent.
  func takePlainLoad(of address: URL, from page: WebKitPage) -> Bool {
    let id = page.tabID
    let rules = pageEngineRules(for: page.profileID)
    guard webKitTabs.page(id) === page,
      rules.engine(for: address, navigation: .byPage(in: .webKit)) == .chromium
    else { return false }
    moveToChromium(id, address: address, earlier: page.addressOnScreen ?? tabEngines[id]?.earlier)
    tabEngines[id]?.staysInChromium = true
    return true
  }

  // MARK: Back

  func canGoBack(_ id: UUID, inPage: Bool) -> Bool { inPage || tabEngines[id]?.earlier != nil }

  /// Returns to the page before the engine changed. The page left now cannot be reached again
  /// with Back, so the button never leads in a circle.
  func returnToEarlierPage(_ id: UUID) {
    guard let address = tabEngines[id]?.earlier else { return }
    if navigateOutsideChromium(id, to: address, earlier: nil) {
      if webKitTabs.page(id) != nil { tabEngines[id]?.earlier = nil }
    } else if navigateInChromium(id, to: address) {
      tabEngines[id]?.earlier = nil
    }
  }

  // MARK: Links

  /// A page arrived in Chromium without Shaar opening it. If it belongs in WebKit, asks the page
  /// how it came there before the tab moves.
  func chromiumPageArrived(_ id: UUID, profileID: UUID) {
    guard webKitTabs.isEnabled, let address = store?.session.page(forTabID: id)?.tab.url else {
      return
    }
    tabEngines[id, default: .init()].visit.arrives(at: address)
    let documentID = pages[id]?.documentID
    guard mayMoveByItself(id, profileID: profileID, documentID: documentID) else { return }
    let asked = ContinuousClock.now
    Task { [weak self] in
      let reply = await self?.runtime.evaluate(
        inTabID: id.uuidString, script: PageArrival.question(for: address))
      guard let self, reply == "true", asked.duration(to: .now) < PageArrival.longestWait,
        mayMoveByItself(id, profileID: profileID, documentID: documentID)
      else { return }
      tabEngines[id]?.visit.moves()
      leaveChromium(id, address: address, earlier: pageBefore(id))
    }
  }

  private func pageBefore(_ id: UUID) -> URL? {
    guard let address = tabEngines[id]?.visit.earlier, NavigationInput.isWebURL(address) else {
      return tabEngines[id]?.earlier
    }
    return address
  }

  /// The facts of this moment. The page can change while it answers.
  private func mayMoveByItself(_ id: UUID, profileID: UUID, documentID: UUID?) -> Bool {
    guard !isClosed, !runtime.isQuitting, liveTabs.contains(id), let state = tabEngines[id],
      state.move == nil, !state.staysInChromium, documentID != nil,
      pages[id]?.documentID == documentID,
      store?.session.profileID(forTabID: id) == profileID,
      store?.session.page(forTabID: id)?.tab.url == state.visit.address
    else { return false }
    return state.visit.mayMove(by: pageEngineRules(for: profileID))
  }

  // MARK: Notice

  private func showEngineNotice(for id: UUID, profileID: UUID, address: URL) {
    guard store?.preferences.noteWebKitNotice(for: address, profileID: profileID) == true else {
      return
    }
    engineNotices[id] = PageEngineNotice(profileID: profileID, address: address)
  }

  /// VoiceOver reads each notice once, also when the user leaves the tab and comes back.
  func announceEngineNotice(for id: UUID) {
    guard engineNotices[id]?.isAnnounced == false else { return }
    engineNotices[id]?.isAnnounced = true
    PageEngineNoticeBar.announce()
  }

  func dismissEngineNotice(for id: UUID) { engineNotices[id] = nil }

  /// Keeps the notice's site in Chromium from now on and moves its tab there.
  func useChromium(insteadOfWebKitIn id: UUID) {
    guard let notice = engineNotices.removeValue(forKey: id) else { return }
    store?.preferences.choosePageEngine(.chromium, for: notice.address, profileID: notice.profileID)
    guard let page = webKitTabs.page(id) else { return }
    let staysInWebKit = pageEngine(for: page.address, profileID: notice.profileID) == .webKit
    moveToChromium(
      id, address: staysInWebKit ? notice.address : page.address, earlier: tabEngines[id]?.earlier)
  }
}

/// The question that a Chromium page answers before its tab moves to WebKit.
enum PageArrival {
  static let longestWait: Duration = .seconds(1)

  /// True only for the page at this address itself, not for an error or a certificate warning that
  /// Chromium shows under it, and only when a link or a redirect brought the tab there: no page
  /// waits for this one as its popup, and it is no reload and no history step.
  static func question(for address: URL) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let encoded = try? encoder.encode(address.absoluteString)
    let literal = encoded.flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    return "location.href===\(literal)&&window.opener===null"
      + "&&performance.getEntriesByType('navigation')[0]?.type==='navigate'"
  }
}
