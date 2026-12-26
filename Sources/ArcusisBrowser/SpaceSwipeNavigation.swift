// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

struct SpaceSwipeNavigation: NSViewRepresentable {
  let store: BrowserStore
  let pager: SpacePagerState
  @Environment(\.layoutDirection) private var layoutDirection

  func makeNSView(context: Context) -> SpaceSwipeMonitorView {
    let view = SpaceSwipeMonitorView()
    view.store = store
    view.pager = pager
    view.isRightToLeft = layoutDirection == .rightToLeft
    return view
  }

  func updateNSView(_ view: SpaceSwipeMonitorView, context: Context) {
    if view.store !== store { view.store = store }
    if view.pager !== pager { view.pager = pager }
    view.isRightToLeft = layoutDirection == .rightToLeft
  }

  static func dismantleNSView(_ view: SpaceSwipeMonitorView, coordinator: ()) {
    view.detachFromWindow()
  }
}

@MainActor
final class SpaceSwipeMonitorView: NSView {
  weak var store: BrowserStore? {
    didSet {
      if oldValue !== store, let store { owner?.attach(self, store: store) }
    }
  }
  weak var pager: SpacePagerState? {
    didSet {
      if oldValue !== pager { owner?.cancelGesture(for: self) }
    }
  }
  var isRightToLeft = false {
    didSet {
      if oldValue != isRightToLeft { owner?.cancelGesture(for: self) }
    }
  }
  private var owner: SpaceSwipeWindowMonitor?
  private var ownerWindowID: ObjectIdentifier?

  isolated deinit {
    detachFromWindow()
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window !== newWindow { detachFromWindow() }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window, let store else { return }
    let id = ObjectIdentifier(window)
    let windowOwner = SpaceSwipeWindowMonitor.owner(for: window)
    owner = windowOwner
    ownerWindowID = id
    windowOwner.attach(self, store: store)
  }

  func detachFromWindow() {
    guard ownerWindowID != nil else { return }
    owner?.detach(self)
    self.owner = nil
    self.ownerWindowID = nil
  }
}

@MainActor
final class SpaceSwipeWindowMonitor {
  private final class WeakClientView {
    weak var value: SpaceSwipeMonitorView?

    init(_ value: SpaceSwipeMonitorView) { self.value = value }
  }

  private final class WeakOwner {
    let identity: ObjectIdentifier
    weak var value: SpaceSwipeWindowMonitor?

    init(_ value: SpaceSwipeWindowMonitor) {
      identity = ObjectIdentifier(value)
      self.value = value
    }
  }

  private static var owners: [ObjectIdentifier: WeakOwner] = [:]

  private weak var window: NSWindow?
  private let windowID: ObjectIdentifier
  private weak var store: BrowserStore?
  private weak var clientView: SpaceSwipeMonitorView?
  private var clientViews: [WeakClientView] = []
  private enum Gesture {
    case idle
    case deciding(CGSize)
    case tracking, momentum
  }

  private var gesture = Gesture.idle
  private weak var activePager: SpacePagerState?
  private var monitor: Any?
  private var closeObserver: NSObjectProtocol?
  private var focusObserver: NSObjectProtocol?
  private lazy var ownership = SpaceSwipeMonitorOwnership(
    install: { [weak self] in self?.installMonitor() },
    remove: { [weak self] in self?.removeMonitor() }
  )

  private init(window: NSWindow) {
    self.window = window
    windowID = ObjectIdentifier(window)
  }

  isolated deinit {
    removeMonitor()
    Self.removeOwner(self)
  }

  static func owner(for window: NSWindow) -> SpaceSwipeWindowMonitor {
    let id = ObjectIdentifier(window)
    if let owner = owners[id]?.value, owner.window === window { return owner }
    let owner = SpaceSwipeWindowMonitor(window: window)
    owners[id] = WeakOwner(owner)
    return owner
  }

  private static func windowDidClose(_ window: NSWindow) {
    let id = ObjectIdentifier(window)
    guard let owner = owners.removeValue(forKey: id)?.value else { return }
    owner.removeMonitor()
  }

  private static func removeOwner(_ owner: SpaceSwipeWindowMonitor) {
    guard owners[owner.windowID]?.identity == ObjectIdentifier(owner) else { return }
    owners.removeValue(forKey: owner.windowID)
  }

  func attach(_ client: AnyObject, store: BrowserStore) {
    if self.store !== store || clientView !== client { cancelGesture() }
    self.store = store
    if let view = client as? SpaceSwipeMonitorView {
      clientViews.removeAll { $0.value == nil || $0.value === view }
      clientViews.append(WeakClientView(view))
      clientView = view
    }
    ownership.attach(client)
  }

  func detach(_ client: AnyObject) {
    if clientView === client { cancelGesture() }
    ownership.detach(client)
    clientViews.removeAll { $0.value == nil || $0.value === client }
    clientView = clientViews.last?.value
    if let clientView { store = clientView.store }
    if !ownership.hasClients {
      store = nil
      Self.removeOwner(self)
    }
  }

  private func installMonitor() {
    guard monitor == nil, let window else { return }
    let center = NotificationCenter.default
    focusObserver = center.addObserver(
      forName: NSWindow.didResignKeyNotification, object: window, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.cancelGesture() }
    }
    closeObserver = center.addObserver(
      forName: NSWindow.willCloseNotification, object: window, queue: .main
    ) { [weak self, weak window] _ in
      MainActor.assumeIsolated {
        guard let window else { return }
        Self.windowDidClose(window)
        self?.ownership.invalidate()
      }
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      guard let self else { return event }
      return self.route(event)
    }
  }

  private func removeMonitor() {
    cancelGesture()
    if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
    focusObserver = nil
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    closeObserver = nil
  }

  private func modalOwnsInput(store: BrowserStore, window: NSWindow) -> Bool {
    store.commandIsOpen || store.sheet != nil || !store.installationRequests.isEmpty
      || !store.websitePermissionRequests.isEmpty || store.savePrompt != nil
      || store.libraryDrawerSection != nil
      || window.attachedSheet != nil || NSApp.modalWindow != nil
  }

  func cancelGesture(for view: SpaceSwipeMonitorView? = nil) {
    guard view == nil || clientView === view else { return }
    activePager?.cancel()
    activePager = nil
    gesture = .idle
  }

  func route(_ event: NSEvent) -> NSEvent? {
    if case .idle = gesture, !event.phase.contains(.began) { return event }
    guard let store, let window, event.window === window, window.isKeyWindow,
      let view = clientView, let pager = view.pager, store.session.spaces.count > 1,
      !event.modifierFlags.contains(.command), !modalOwnsInput(store: store, window: window)
    else {
      cancelGesture()
      return event
    }
    if event.phase.contains(.began) {
      cancelGesture()
      guard event.hasPreciseScrollingDeltas,
        view.bounds.contains(view.convert(event.locationInWindow, from: nil))
      else { return event }
      gesture = .deciding(.zero)
    }
    if event.phase.contains(.cancelled) || event.phase.contains(.ended) {
      guard case .tracking = gesture else {
        cancelGesture()
        return event
      }
      let cancelled = event.phase.contains(.cancelled)
      gesture = cancelled ? .idle : .momentum
      activePager = nil
      pager.finish(store: store, cancelled: cancelled, timestamp: event.timestamp)
      return nil
    }
    if !event.momentumPhase.isEmpty {
      guard case .momentum = gesture else { return event }
      if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
        gesture = .idle
      }
      return nil
    }
    guard !event.phase.isEmpty else { return event }
    var deltaX = event.scrollingDeltaX
    guard deltaX.isFinite, event.scrollingDeltaY.isFinite, event.timestamp.isFinite else {
      cancelGesture()
      return event
    }
    switch gesture {
    case .idle, .momentum: return event
    case .deciding(var travel):
      travel.width += deltaX
      travel.height += event.scrollingDeltaY
      switch SpaceSwipeNavigationDecision.direction(of: travel) {
      case nil:
        gesture = .deciding(travel)
        return event
      case .vertical:
        gesture = .idle
        return event
      case .horizontal:
        gesture = .tracking
        activePager = pager
        pager.begin()
        deltaX = travel.width
      }
    case .tracking: break
    }
    guard
      let index = store.session.spaces.firstIndex(where: { $0.id == store.session.selectedSpaceID })
    else {
      cancelGesture()
      return event
    }
    pager.move(
      delta: SpacePagerDecision.logicalDelta(
        deltaX, isRightToLeft: view.isRightToLeft),
      timestamp: event.timestamp, index: index,
      count: store.session.spaces.count)
    return nil
  }

  func route(
    _ event: NSEvent, deltaX: CGFloat, deltaY: CGFloat, eventWindow: NSWindow? = nil
  ) -> NSEvent? {
    guard let store, let window, store.session.spaces.count > 1 else { return event }
    guard (eventWindow ?? event.window) === window, !event.modifierFlags.contains(.command) else {
      return event
    }
    let result = SpaceSwipeNavigationDecision.route(
      deltaX: deltaX,
      deltaY: deltaY,
      eventBelongsToWindow: true,
      commandPressed: false,
      modalOwnsInput: modalOwnsInput(store: store, window: window),
      isRightToLeft: clientView?.isRightToLeft ?? false
    ) { offset in
      store.cycleSpace(by: offset)
    }
    return result == .consumed ? nil : event
  }
}

@MainActor
final class SpaceSwipeMonitorOwnership {
  private let install: () -> Void
  private let remove: () -> Void
  private final class WeakClient {
    weak var value: AnyObject?

    init(_ value: AnyObject) {
      self.value = value
    }
  }

  private var clients: [ObjectIdentifier: WeakClient] = [:]
  private var isInstalled = false

  var hasClients: Bool {
    removeDestroyedClients()
    return !clients.isEmpty
  }

  init(install: @escaping () -> Void, remove: @escaping () -> Void) {
    self.install = install
    self.remove = remove
  }

  func attach(_ client: AnyObject) {
    removeDestroyedClients()
    let wasEmpty = clients.isEmpty
    clients[ObjectIdentifier(client)] = WeakClient(client)
    if wasEmpty, !isInstalled {
      install()
      isInstalled = true
    }
  }

  func detach(_ client: AnyObject) {
    clients.removeValue(forKey: ObjectIdentifier(client))
    if clients.isEmpty { invalidate() }
  }

  private func removeDestroyedClients() {
    clients = clients.filter { $0.value.value != nil }
    if clients.isEmpty { invalidate() }
  }

  func invalidate() {
    clients.removeAll()
    guard isInstalled else { return }
    remove()
    isInstalled = false
  }
}

enum SpaceSwipeRoutingResult: Equatable {
  case consumed
  case forwarded
}

enum SpaceSwipeNavigationDecision {
  /// A finger rarely starts in a straight line, so the first point or two says nothing.
  static let decidingTravel: CGFloat = 4

  /// The way a gesture goes, or nil while it is too short to tell.
  static func direction(of travel: CGSize) -> Axis? {
    guard max(abs(travel.width), abs(travel.height)) >= decidingTravel else { return nil }
    return abs(travel.width) > abs(travel.height) ? .horizontal : .vertical
  }

  static func route(
    deltaX: CGFloat,
    deltaY: CGFloat,
    eventBelongsToWindow: Bool,
    commandPressed: Bool,
    modalOwnsInput: Bool,
    isRightToLeft: Bool = false,
    cycleSpace: (Int) -> Void
  ) -> SpaceSwipeRoutingResult {
    guard eventBelongsToWindow, !commandPressed, !modalOwnsInput,
      abs(deltaX) > abs(deltaY), deltaX != 0
    else { return .forwarded }
    let delta = SpacePagerDecision.logicalDelta(deltaX, isRightToLeft: isRightToLeft)
    cycleSpace(delta > 0 ? -1 : 1)
    return .consumed
  }
}
