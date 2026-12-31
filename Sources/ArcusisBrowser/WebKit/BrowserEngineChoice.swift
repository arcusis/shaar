// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore

/// What a window remembers about the engine of one tab.
struct TabEngineState {
  /// An address that opens as soon as Chromium has closed the page, in the engine it needs.
  struct Move {
    let address: URL
    let earlier: URL?
    /// The user asked for WebKit on this site. It counts from the moment the page has closed.
    var choosesWebKit = false
  }

  var visit = ChromiumVisit()
  /// The page the tab showed in the other engine. Back returns to it, and older ones are lost.
  var earlier: URL?
  /// Whether the Chromium page has a page of its own to go back to.
  var pageCanGoBack = false
  /// A WebKit page led to a plain http address. Chromium may turn that into https, which must not
  /// move the tab back, or two engines could send it back and forth.
  var staysInChromium = false
  /// Keep the policy across a renderer restart, independently of the agent activity badge.
  var refusesLocalNetwork = false
  /// The original loopback page of a user tab, or a URL explicitly opened by the agent.
  /// Only the latter already has an allowance on the current Chromium handle.
  enum LocalPage: Equatable {
    case existing(URL)
    case allowed(URL)

    var url: URL {
      switch self {
      case .existing(let url), .allowed(let url): url
      }
    }
  }
  var localPage: LocalPage?
  var move: Move?
  /// The question "Leave this page?" that Chromium asks before the move.
  var leaveDialogID: String?
  /// The old page has closed, and the next one opens in a moment, in another engine or profile.
  var isReopening = false
  /// The site whose offer to open in WebKit the user dismissed in this tab.
  var declinedSite: String?
}

/// What the bar above a page says about its engine.
struct PageEngineNotice: Equatable {
  enum Kind: Equatable {
    /// The page runs in WebKit. Shown once per service, and each time that a muted tab opens
    /// where its sound starts with a press.
    case usesWebKit(soundNeedsPress: Bool)
    /// The page belongs in WebKit, but Chromium has it and it may not move without a question.
    case offersWebKit
    /// Protected video on the page does not play in WebKit, and so in neither engine.
    case offersSafari
  }

  let profileID: UUID
  /// The page that the notice is about. Its button applies to this address.
  let address: URL
  let kind: Kind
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
    if webKitTabs.page(tab.id) != nil { return true }
    if tab.soundNeedsPress { tabsMutedByUser.insert(tab.id) }
    let isMuted = tabsMutedByUser.contains(tab.id)
    guard tabEngines[tab.id]?.refusesLocalNetwork != true,
      pageEngine(for: tab.url, profileID: profileID) == .webKit,
      webKitTabs.open(
        tab.id, profileID: profileID, address: tab.url, isMuted: isMuted)
    else {
      store?.setSoundNeedsPress(false, for: tab.id)
      tabEngines[tab.id, default: .init()].visit.shaarOpensAddress()
      return false
    }
    tabsRestartingRenderer.remove(tab.id)
    clearTabNotice(for: tab.id)
    store?.setSoundNeedsPress(isMuted, for: tab.id)
    showEngineNotice(
      for: tab.id, profileID: profileID, address: tab.url,
      soundNeedsPress: isMuted && !webKitTabs.canMute)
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
    let wantsNativeFile = store?.isPrivate == false && NativeFileTabs.routesToNativeViewer(address)
    if let nativePage = nativeFileTabs.page(id) {
      if wantsNativeFile {
        nativePage.load(address)
        nativeFilePageChanged(nativePage)
      } else {
        let isolated = tabEngines[id]?.refusesLocalNetwork == true
        nativeFileTabs.close(id)
        store?.forgetPageFailure(id)
        tabEngines[id] = TabEngineState(earlier: earlier, refusesLocalNetwork: isolated)
        if isolated { rememberLocalPage(id, url: address) }
        store?.nativeTabChanged(id, url: address, title: "")
        tabsToOpenBehind.insert(id)
        reconcile()
      }
      return true
    }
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
    guard isClosing || engine == .webKit || wantsNativeFile, liveTabs.contains(id) else {
      tabEngines[id, default: .init()].staysInChromium = false
      tabEngines[id]?.visit.shaarOpensAddress()
      return false
    }
    leaveChromium(id, address: address, earlier: earlier)
    return true
  }

  // MARK: Changing the engine

  /// Closes the Chromium page and keeps the tab. The page may first ask whether to leave it.
  private func leaveChromium(
    _ id: UUID, address: URL, earlier: URL?, choosesWebKit: Bool = false
  ) {
    tabEngines[id, default: .init()].move = .init(
      address: address, earlier: earlier, choosesWebKit: choosesWebKit)
    dismissOffer(for: id)
    if lastActivatedTabID == id { lastActivatedTabID = nil }
    forgetOverriddenMute(id)
    tabsRestartingRenderer.insert(id)
    runtime.closeTabID(id.uuidString)
  }

  /// Opens the tab again once its Chromium page has closed. False when no move waits for it.
  func openAfterChromiumClosed(_ id: UUID) -> Bool {
    guard let move = tabEngines[id]?.move else { return false }
    tabEngines[id]?.move = nil
    tabEngines[id]?.earlier = move.earlier
    if move.choosesWebKit, let profileID = store?.session.profileID(forTabID: id) {
      store?.preferences.openSiteInWebKit(move.address, profileID: profileID)
    }
    tabsRestartingRenderer.remove(id)
    store?.nativeTabChanged(
      id, url: move.address, title: "",
      allowLocalFileTransition: NavigationInput.isLocalFileURL(move.address))
    tabsToOpenBehind.insert(id)
    reopenSoon(id)
    return true
  }

  /// Opens the tab again after the callback about its closed page has ended.
  func reopenSoon(_ id: UUID) {
    tabEngines[id, default: .init()].isReopening = true
    Task { [weak self] in
      self?.reconcile()
      self?.tabEngines[id]?.isReopening = false
    }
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

  /// The question went away without an answer from Shaar, for example because it ran out. The
  /// developer tools can answer it with Leave, and then the page closes a moment later.
  func leaveDialogDismissed(_ dialogID: String) {
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(2))
      self?.leaveDialogAnswered(dialogID, accepted: false)
    }
  }

  /// Navigation can leave a WebKit tab without giving the agent access to its document.
  func navigateFromWebKitForAgent(_ id: UUID, to address: URL) -> Bool {
    guard !isClosed, let page = webKitTabs.page(id),
      store?.session.profileID(forTabID: id) == page.profileID
    else { return false }
    let current = page.address
    if let origin = SiteOrigin.string(for: current), origin == SiteOrigin.string(for: address),
      pageEngine(for: address, profileID: page.profileID) == .webKit
    {
      page.load(address)
    } else {
      moveToChromium(id, address: address, earlier: current, isolated: true)
    }
    return !failedTabs.contains(id)
  }

  private func moveToChromium(_ id: UUID, address: URL, earlier: URL?, isolated: Bool = false) {
    webKitTabs.close(id)
    store?.forgetPageFailure(id)
    tabEngines[id] = TabEngineState(earlier: earlier, refusesLocalNetwork: isolated)
    if isolated { rememberLocalPage(id, url: address) }
    store?.nativeTabChanged(id, url: address, title: "")
    tabsToOpenBehind.insert(id)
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

  // MARK: Site controls

  /// Whether WebKit would open the page if the user chose it for the site. Not every address may
  /// leave Chromium, and private windows and small link windows never use WebKit.
  func offersWebKit(for target: SiteControlTarget) -> Bool {
    guard webKitTabs.isEnabled, store?.isPrivate == false else { return false }
    var rules = pageEngineRules(for: target.profileID)
    rules.choices.choose(.webKit, for: target.url)
    return rules.engine(for: target.url) == .webKit
  }

  /// Moves the tab and keeps the site in WebKit from now on. If the user stays on a page that asks
  /// whether to leave it, nothing changes.
  func openSiteInWebKit(_ target: SiteControlTarget) {
    guard offersWebKit(for: target) else { return }
    leaveChromium(
      target.tabID, address: target.url, earlier: pageBefore(target.tabID), choosesWebKit: true)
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

  /// Opens a link of a WebKit page in a tab of its own. Like a popup, the tab keeps the engine of
  /// its page, and so its sign-in.
  func openLinkInNewTab(_ address: URL, from page: WebKitPage, inFront: Bool) {
    guard let store else { return }
    let tab = BrowserTab(url: address)
    let engine = pageEngineRules(for: page.profileID)
      .engine(for: address, navigation: .byPage(in: .webKit))
    if engine == .webKit {
      webKitTabs.open(
        tab.id, profileID: page.profileID, address: address, openerID: page.tabID)
    }
    let opened = store.nativeTabOpened(
      tab, profileID: page.profileID, openerID: page.tabID, foreground: inFront)
    if !opened { webKitTabs.close(tab.id) }
  }

  /// A page arrived in Chromium without Shaar opening it. If it belongs in WebKit, asks the page
  /// how it came there before the tab moves.
  func chromiumPageArrived(_ id: UUID, profileID: UUID) {
    guard webKitTabs.isEnabled, let address = store?.session.page(forTabID: id)?.tab.url else {
      return
    }
    tabEngines[id, default: .init()].visit.arrives(at: address)
    let documentID = pages[id]?.documentID
    guard mayMoveByItself(id, profileID: profileID, documentID: documentID) else {
      offerWebKit(for: id, profileID: profileID, documentID: documentID)
      return
    }
    let asked = ContinuousClock.now
    Task { [weak self] in
      let reply = await self?.runtime.evaluate(
        inTabID: id.uuidString, script: PageArrival.question(for: address))
      guard let self else { return }
      guard reply == "true", asked.duration(to: .now) < longestArrivalWait,
        mayMoveByItself(id, profileID: profileID, documentID: documentID)
      else { return offerWebKit(for: id, profileID: profileID, documentID: documentID) }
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
    guard isStillShown(id, profileID: profileID, documentID: documentID),
      let state = tabEngines[id], !state.staysInChromium, !state.refusesLocalNetwork
    else { return false }
    return state.visit.mayMove(by: pageEngineRules(for: profileID))
  }

  private func isStillShown(_ id: UUID, profileID: UUID, documentID: UUID?) -> Bool {
    guard !isClosed, !runtime.isQuitting, liveTabs.contains(id), let state = tabEngines[id],
      state.move == nil, documentID != nil, pages[id]?.documentID == documentID,
      store?.session.profileID(forTabID: id) == profileID
    else { return false }
    return store?.session.page(forTabID: id)?.tab.url == state.visit.address
  }

  // MARK: Offer

  /// A player that stays in Chromium cannot play protected video. A sign-in or typed text may tie
  /// the page to its tab, so the user decides.
  private func offerWebKit(for id: UUID, profileID: UUID, documentID: UUID?) {
    guard isStillShown(id, profileID: profileID, documentID: documentID),
      let state = tabEngines[id],
      let address = state.visit.address
    else { return }
    let site = ProtectedVideoSites.site(for: address)
    guard pageEngineRules(for: profileID).engine(for: address) == .webKit,
      state.declinedSite != site
    else { return dismissOffer(for: id) }
    let earlier = engineNotices[id]
    let isSameOffer =
      earlier?.kind == .offersWebKit
      && earlier.flatMap { ProtectedVideoSites.site(for: $0.address) } == site
    engineNotices[id] = PageEngineNotice(
      profileID: profileID, address: address, kind: .offersWebKit,
      isAnnounced: isSameOffer && earlier?.isAnnounced == true)
  }

  /// Opens the offered page. The site keeps its rule, so there is no choice to save.
  func acceptWebKitOffer(for id: UUID) {
    guard let notice = engineNotices.removeValue(forKey: id), liveTabs.contains(id) else { return }
    // The page may have gone on to another title without a new document.
    let current = store?.session.page(forTabID: id)?.tab.url ?? notice.address
    let rules = pageEngineRules(for: notice.profileID)
    let address = rules.engine(for: current) == .webKit ? current : notice.address
    leaveChromium(id, address: address, earlier: pageBefore(id))
  }

  /// Chromium no longer shows the page that the offer is about.
  func dismissOffer(for id: UUID) {
    if engineNotices[id]?.kind == .offersWebKit { engineNotices[id] = nil }
  }

  // MARK: Notice

  /// The clip can still start, for example after a sign-in, and then the notice goes.
  func protectedVideo(in page: WebKitPage, fails: Bool) {
    let id = page.tabID
    guard webKitTabs.page(id) === page else { return }
    guard fails else { return dismissSafariOffer(for: id) }
    engineNotices[id] = PageEngineNotice(
      profileID: page.profileID, address: page.address, kind: .offersSafari)
  }

  func dismissSafariOffer(for id: UUID) {
    if engineNotices[id]?.kind == .offersSafari { engineNotices[id] = nil }
  }

  private func openInSafari(_ id: UUID) {
    dismissSafariOffer(for: id)
    guard let page = webKitTabs.page(id), let safari = WebKitPageSetup.safari else { return }
    NSWorkspace.shared.open(
      [page.address], withApplicationAt: safari, configuration: NSWorkspace.OpenConfiguration())
  }

  private func showEngineNotice(
    for id: UUID, profileID: UUID, address: URL, soundNeedsPress: Bool
  ) {
    let isSeen = store?.preferences.hasSeenWebKitNotice(for: address, profileID: profileID) != false
    guard !isSeen || soundNeedsPress else { return }
    engineNotices[id] = PageEngineNotice(
      profileID: profileID, address: address, kind: .usesWebKit(soundNeedsPress: soundNeedsPress))
  }

  /// The bar is on screen. VoiceOver reads each notice once, also when the user leaves the tab and
  /// comes back.
  func engineNoticeAppeared(for id: UUID) {
    guard let notice = engineNotices[id], !notice.isAnnounced else { return }
    engineNotices[id]?.isAnnounced = true
    if case .usesWebKit = notice.kind { noteAsSeen(notice, in: id) }
    PageEngineNoticeBar.announce(notice.kind)
  }

  /// Tabs that opened behind can wait with the same notice. One of them is enough.
  private func noteAsSeen(_ notice: PageEngineNotice, in id: UUID) {
    store?.preferences.noteWebKitNotice(for: notice.address, profileID: notice.profileID)
    let site = ProtectedVideoSites.site(for: notice.address)
    engineNotices = engineNotices.filter { tab, other in
      tab == id || other.kind != .usesWebKit(soundNeedsPress: false)
        || other.profileID != notice.profileID
        || ProtectedVideoSites.site(for: other.address) != site
    }
  }

  func dismissEngineNotice(for id: UUID) {
    guard let notice = engineNotices.removeValue(forKey: id), notice.kind == .offersWebKit else {
      return
    }
    tabEngines[id]?.declinedSite = ProtectedVideoSites.site(for: notice.address)
  }

  func performEngineNotice(for id: UUID) {
    switch engineNotices[id]?.kind {
    case .usesWebKit: useChromium(insteadOfWebKitIn: id)
    case .offersWebKit: acceptWebKitOffer(for: id)
    case .offersSafari: openInSafari(id)
    case nil: break
    }
  }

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
