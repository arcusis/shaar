// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import WebKit

enum WebKitPageFailure: String {
  /// The page's process ended.
  case processEnded = "crashed"
  /// The address could not be loaded, so there is no page to show.
  case loadFailed = "load_failed"
}

/// What a WebKit page tells the window that shows it.
@MainActor
protocol WebKitPageDelegate: AnyObject {
  /// The address, title, loading state, history or capture state changed.
  func pageChanged(_ page: WebKitPage)
  /// Whether another engine takes the tab to open this address. The page is closed then.
  func page(_ page: WebKitPage, handsOver address: URL) -> Bool
  func pageCommittedDocument(_ page: WebKitPage)
  func page(_ page: WebKitPage, failed failure: WebKitPageFailure)
  func page(
    _ page: WebKitPage, asks dialog: WebKitDialog,
    reply: @escaping (_ accepted: Bool, String?) -> Void)
  func page(
    _ page: WebKitPage, requests kinds: [WebsitePermissionKind], for origin: String,
    reply: @escaping (_ allowed: Bool) -> Void)
  /// Returns the view of the new page, or nil when it may not open.
  func page(
    _ page: WebKitPage, opensPopup configuration: WKWebViewConfiguration
  ) -> WKWebView?
  /// The user opens a link in a tab of its own, as with Command-click.
  func page(_ page: WebKitPage, opensLink address: URL, inFront: Bool)
  func page(_ page: WebKitPage, started download: WKDownload)
  func pageBlockedExternalLink(_ page: WebKitPage)
  func pageAskedToClose(_ page: WebKitPage)
}

/// One tab's page, shown by WebKit instead of Chromium.
@MainActor
final class WebKitPage: NSObject {
  static let zoomLevels: [CGFloat] = [
    0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5,
  ]

  let tabID: UUID
  let profileID: UUID
  let view: WKWebView
  /// The tab whose page opened this one for a link or a popup.
  let openerID: UUID?
  weak var delegate: WebKitPageDelegate?
  var findQuery: String?
  var visits = WebKitVisitLog()
  private var observations: [NSKeyValueObservation] = []
  /// Only a closed fullscreen tab needs an owner outside the tab list. The exit deadline
  /// releases it even if WebKit never reports the final state.
  private static var closingPages: Set<WebKitPage> = []
  private var fullscreenEnd: NSKeyValueObservation?
  private var afterFullscreen: (() -> Void)?
  private var fullscreenLimit: Task<Void, Never>?
  var longestFullscreenExit: Duration = .seconds(2)
  private var hasAskedToLeave = false
  private var keepsPageAfterFullscreen = true
  isolated deinit {
    fullscreenLimit?.cancel()
  }

  /// The address of the page on screen, or of the first one while it loads.
  private var pageAddress: URL
  /// The address that Shaar asked for, shown until its load ends or the page starts another one.
  private var requested: (address: URL, load: WKNavigation?)?
  /// A load that was stopped, maybe before WebKit began it. WebKit goes on with one that early.
  private var stopped: (address: URL, load: WKNavigation?)?
  /// The address that could not be loaded. The view still holds the page before it, if any.
  private(set) var failedAddress: URL?

  convenience init(
    tabID: UUID, profileID: UUID, address: URL, configuration: WKWebViewConfiguration,
    openerID: UUID? = nil
  ) {
    self.init(
      tabID: tabID, profileID: profileID, address: address,
      view: WebKitPageView(frame: .zero, configuration: configuration), openerID: openerID)
  }

  init(
    tabID: UUID, profileID: UUID, address: URL, view: WKWebView, openerID: UUID? = nil
  ) {
    self.openerID = openerID
    self.tabID = tabID
    self.profileID = profileID
    pageAddress = address
    self.view = view
    super.init()
    view.navigationDelegate = self
    view.uiDelegate = self
    view.allowsBackForwardNavigationGestures = true
    observeView()
  }

  /// The address of what the tab shows. It outlives the page's process.
  var address: URL { failedAddress ?? requested?.address ?? pageAddress }
  var title: String { failedAddress == nil ? view.title ?? "" : "" }
  /// The web page that Back returns to when the tab leaves this one, whatever loads now.
  var addressOnScreen: URL? {
    view.backForwardList.currentItem.map(\.url).flatMap { NavigationInput.isWebURL($0) ? $0 : nil }
  }
  /// Whether nothing has arrived in the page. Its opener can write into a popup without a load.
  var hasNoDocument: Bool { view.backForwardList.currentItem == nil && title.isEmpty }
  var canGoBack: Bool { coversEarlierPage || view.canGoBack }
  var canGoForward: Bool { view.canGoForward }
  var isLoading: Bool { view.isLoading && stopped == nil }
  /// Whether the page on screen is the one the tab names, and nothing else loads.
  var isSettled: Bool { !view.isLoading && requested == nil && failedAddress == nil }
  private var coversEarlierPage: Bool { failedAddress != nil && view.url != nil }

  func load(_ url: URL) {
    failedAddress = nil
    stopped = nil
    requested = (url, view.load(URLRequest(url: url)))
    delegate?.pageChanged(self)
  }

  func reload(bypassingCache: Bool) {
    guard failedAddress == nil, view.url != nil else { return load(address) }
    _ = bypassingCache ? view.reloadFromOrigin() : view.reload()
  }

  func stop() {
    stopped = requested
    requested = nil
    view.stopLoading()
    delegate?.pageChanged(self)
  }

  func goBack() {
    guard coversEarlierPage else {
      view.goBack()
      return
    }
    failedAddress = nil
    pageAddress = view.url ?? pageAddress
    delegate?.pageCommittedDocument(self)
    delegate?.pageChanged(self)
  }

  func goForward() { view.goForward() }

  func setMuted(_ muted: Bool) { WebKitPrivateInterface.setMuted(muted, for: view) }

  /// Accepts the same action names as the Chromium page. The level belongs to this tab.
  func zoom(_ action: String) -> Bool {
    guard let level = Self.zoomLevel(after: action, from: view.pageZoom) else { return false }
    view.pageZoom = level
    return true
  }

  static func zoomLevel(after action: String, from current: CGFloat) -> CGFloat? {
    let margin = 0.001
    switch action {
    case "in": return zoomLevels.first { $0 > current + margin } ?? zoomLevels.last
    case "out": return zoomLevels.last { $0 < current - margin } ?? zoomLevels.first
    case "reset": return 1
    default: return nil
    }
  }

  /// Ends the page. During fullscreen WebKit has moved the view into a window of its own, and it
  /// can crash when the view goes away before it is back. So playback stops at once, and the rest
  /// waits for the end of fullscreen.
  func close() {
    delegate = nil
    observations.removeAll()
    view.stopLoading()
    view.navigationDelegate = nil
    view.uiDelegate = nil
    guard view.isInFullscreen else { return endPage() }
    view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
    Self.closingPages.insert(self)
    leaveFullscreen(keepsPage: false) { [weak self] in self?.endPage() }
  }

  var isLeavingFullscreen: Bool { afterFullscreen != nil }

  /// Runs the action once WebKit has put the view back. After a request while the view still enters
  /// fullscreen no window has the keyboard, so it waits until the view is there. A view that never
  /// arrives holds nothing up for longer than the limit.
  func leaveFullscreen(keepsPage: Bool = true, then action: @escaping () -> Void) {
    afterFullscreen = action
    keepsPageAfterFullscreen = keepsPage
    hasAskedToLeave = false
    startFullscreenLimit()
    fullscreenEnd = view.observe(\.fullscreenState, options: .initial) { [weak self] _, _ in
      // WebKit reports the state in the middle of its own work with the view.
      Task { @MainActor [weak self] in self?.continueLeavingFullscreen() }
    }
  }

  /// The way in and the way out each have the whole limit. WebKit can crash when it loses the view
  /// on the way out.
  private func startFullscreenLimit() {
    fullscreenLimit?.cancel()
    fullscreenLimit = Task { [weak self, limit = longestFullscreenExit] in
      try? await Task.sleep(for: limit)
      if !Task.isCancelled { self?.endOfFullscreen() }
    }
  }

  private func continueLeavingFullscreen() {
    guard afterFullscreen != nil else { return }
    switch view.fullscreenState {
    case .inFullscreen where !hasAskedToLeave:
      hasAskedToLeave = true
      startFullscreenLimit()
      askToLeaveFullscreen()
    case .notInFullscreen: endOfFullscreen()
    default: break
    }
  }

  /// A page that goes on leaves as with Escape. The other call reports the end before WebKit has put
  /// the view back, which is good enough only for a page that ends.
  private func askToLeaveFullscreen() {
    if keepsPageAfterFullscreen, let window = view.window {
      window.cancelOperation(nil)
    } else {
      view.closeAllMediaPresentations(completionHandler: nil)
    }
  }

  private func endOfFullscreen() {
    let action = afterFullscreen
    afterFullscreen = nil
    fullscreenEnd = nil
    fullscreenLimit?.cancel()
    fullscreenLimit = nil
    Self.closingPages.remove(self)
    withExtendedLifetime(self) { action?() }
  }

  /// WebKit ends a page only when its view is freed, and AppKit may hold the view longer than the
  /// tab. An empty page ends the scripts and the video of this one at once.
  private func endPage() {
    view.closeAllMediaPresentations(completionHandler: nil)
    view.loadHTMLString("", baseURL: nil)
    view.removeFromSuperview()
  }

  func showFailedLoad(of url: URL) {
    requested = nil
    failedAddress = url
    delegate?.pageChanged(self)
    delegate?.page(self, failed: .loadFailed)
  }

  /// Whether this is the load that was stopped before WebKit asked about it. It is refused once.
  func refusesStoppedLoad(_ action: WKNavigationAction) -> Bool {
    guard let address = stopped?.address, action.targetFrame?.isMainFrame == true else {
      return false
    }
    stopped = nil
    return action.request.url == address
  }

  func startedLoading(_ load: WKNavigation?) {
    if let load, load === stopped?.load { return view.stopLoading() }
    stopped = nil
    failedAddress = nil
    if load !== requested?.load { requested = nil }
    delegate?.pageChanged(self)
  }

  /// A load that ended without a page leaves the page before it on screen.
  func stoppedLoading(_ load: WKNavigation?) {
    if load === stopped?.load { stopped = nil }
    if load === requested?.load { requested = nil }
    delegate?.pageChanged(self)
  }

  private func observeView() {
    observations = [
      observe(\.url), observe(\.title), observe(\.isLoading), observe(\.canGoBack),
      observe(\.canGoForward), observe(\.cameraCaptureState), observe(\.microphoneCaptureState),
    ]
  }

  private func observe<Value>(_ key: KeyPath<WKWebView, Value>) -> NSKeyValueObservation {
    view.observe(key) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.viewChanged() }
    }
  }

  private func viewChanged() {
    if !view.isLoading { requested = nil }
    if let url = view.url, !view.isLoading || isSameSite(url) { pageAddress = url }
    delegate?.pageChanged(self)
  }

  /// WebKit reports the next page's address while the current page still shows. Another site's
  /// address waits for its page, or a site could show its own content under that address.
  private func isSameSite(_ url: URL) -> Bool {
    SiteOrigin.string(for: url) == SiteOrigin.string(for: pageAddress)
  }

  func committedDocument() {
    findQuery = nil
    requested = nil
    pageAddress = view.url ?? pageAddress
    delegate?.pageCommittedDocument(self)
    delegate?.pageChanged(self)
  }
}
