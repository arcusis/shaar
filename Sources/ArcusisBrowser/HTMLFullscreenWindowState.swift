// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Decides where a page goes when it asks for fullscreen, and when it comes back (#4094).
///
/// The page gets a window of its own, so that the browser window stays as it was. A browser window
/// that is already fullscreen keeps the page and lets it fill the window: macOS does not let a
/// second window go fullscreen from there.
struct HTMLFullscreenWindowState {
  typealias Instant = ContinuousClock.Instant

  /// What macOS says about the windows at one moment.
  struct Surroundings {
    var browserIsFullscreen = false
    /// macOS is animating the browser window into or out of its own fullscreen.
    var browserIsAnimating = false
    var browserIsOnActiveSpace = true
    /// macOS draws the browser window again after the fullscreen window has left.
    var browserIsDrawn = true
    var pageWindowIsOnActiveSpace = true
    /// Several displays share one Space, so native fullscreen would blank the others.
    var displaysShareSpace = false
  }

  enum Action: Equatable {
    /// The page fills the browser window, which is fullscreen already.
    case fillBrowserWindow
    case restoreBrowserWindow
    /// Show the page in its own window, in native fullscreen or over the whole display.
    case openPageWindow(native: Bool)
    case leaveNativeFullscreen
    /// Put the page back into the browser window and close its own window.
    case returnPage
  }

  /// Why the page cannot get its window yet.
  enum Obstacle: Equatable {
    case browserAnimation
    /// The Space of the browser window is not in front yet.
    case spaceChange
  }

  enum Phase: Equatable {
    case idle
    case waiting(for: Obstacle, until: Instant)
    case inBrowserWindow
    case entering(since: Instant)
    case shown(native: Bool)
    case leaving(since: Instant)
    case returning(since: Instant)
  }

  static let animationLimit = Duration.seconds(3)
  static let spaceLimit = Duration.seconds(1)
  static let returnLimit = Duration.milliseconds(500)

  private(set) var phase = Phase.idle
  /// The page wants fullscreen.
  private(set) var isRequested = false
  /// The page still says fullscreen, but the app has ended it.
  private var mustDismissPage = false

  /// The page is on its way into or out of its own window.
  var isMoving: Bool {
    switch phase {
    case .entering, .leaving, .returning: true
    case .idle, .waiting, .inBrowserWindow, .shown: false
    }
  }

  private var isLeaving: Bool {
    if case .leaving = phase { return true }
    return false
  }

  var ownsPageWindow: Bool {
    if case .shown = phase { return true }
    return isMoving
  }

  var isPresented: Bool {
    if case .shown = phase { return true }
    return phase == .inBrowserWindow
  }

  /// When to look again although macOS reports nothing.
  var deadline: Instant? {
    switch phase {
    case .idle, .inBrowserWindow, .shown: nil
    case .waiting(_, until: let limit): limit
    case .entering(let since), .leaving(let since): since + Self.animationLimit
    case .returning(let since): since + Self.returnLimit
    }
  }

  mutating func request(_ requested: Bool) {
    isRequested = requested
    mustDismissPage = false
  }

  /// Returns true once after the app has ended a fullscreen that the page still asks for.
  mutating func takeDismissal() -> Bool {
    defer { mustDismissPage = false }
    return mustDismissPage
  }

  // MARK: - Reports about the page's own window

  mutating func pageWindowEntered() {
    guard case .entering = phase else { return }
    phase = .shown(native: true)
  }

  mutating func pageWindowFailedToEnter(now: Instant = .now) {
    guard case .entering = phase else { return }
    dismiss()
    phase = .returning(since: now)
  }

  /// The user can leave with the green button. The page then has to follow.
  mutating func pageWindowWillExit(now: Instant = .now) {
    guard ownsPageWindow, !isLeaving else { return }
    dismiss()
    phase = .leaving(since: now)
  }

  mutating func pageWindowExited(now: Instant = .now) {
    guard ownsPageWindow else { return }
    // A page that asked again during the exit gets a new window after the return.
    if !isLeaving { dismiss() }
    phase = .returning(since: now)
  }

  /// The browser window leaves its own fullscreen while a page fills it.
  mutating func browserWindowWillExit() {
    guard phase == .inBrowserWindow else { return }
    dismiss()
  }

  /// The browser window or the page goes away. There is no time for an animation.
  mutating func endNow() -> Action? {
    dismiss()
    defer { phase = .idle }
    if ownsPageWindow { return .returnPage }
    return phase == .inBrowserWindow ? .restoreBrowserWindow : nil
  }

  // MARK: - Next step

  mutating func next(_ surroundings: Surroundings, now: Instant = .now) -> Action? {
    switch phase {
    case .idle:
      guard isRequested else { return nil }
      return place(surroundings, now: now)
    case .waiting:
      guard isRequested else {
        phase = .idle
        return nil
      }
      return place(surroundings, now: now)
    case .inBrowserWindow:
      guard !isRequested else { return nil }
      phase = .idle
      return .restoreBrowserWindow
    case .entering(let since):
      // An exit during the entry waits for its end: macOS ignores a second toggle until then.
      guard now - since >= Self.animationLimit else { return nil }
      dismiss()
      return comeBack()
    case .shown(let native):
      guard !isRequested else { return nil }
      // Leaving a fullscreen Space that is not in front would pull the user back into it.
      guard native, surroundings.pageWindowIsOnActiveSpace else { return comeBack() }
      phase = .leaving(since: now)
      return .leaveNativeFullscreen
    case .leaving(let since):
      return now - since >= Self.animationLimit ? comeBack() : nil
    case .returning(let since):
      let isReady = surroundings.browserIsDrawn && surroundings.browserIsOnActiveSpace
      return isReady || now - since >= Self.returnLimit ? comeBack() : nil
    }
  }

  private mutating func place(_ surroundings: Surroundings, now: Instant) -> Action? {
    if let obstacle = Self.obstacle(in: surroundings) {
      wait(for: obstacle, now: now)
      return nil
    }
    if surroundings.browserIsFullscreen {
      phase = .inBrowserWindow
      return .fillBrowserWindow
    }
    let native = !surroundings.displaysShareSpace
    phase = native ? .entering(since: now) : .shown(native: false)
    return .openPageWindow(native: native)
  }

  private static func obstacle(in surroundings: Surroundings) -> Obstacle? {
    if surroundings.browserIsAnimating { return .browserAnimation }
    return surroundings.browserIsOnActiveSpace ? nil : .spaceChange
  }

  private mutating func wait(for obstacle: Obstacle, now: Instant) {
    guard case .waiting(for: obstacle, until: let limit) = phase else {
      phase = .waiting(
        for: obstacle,
        until: now + (obstacle == .browserAnimation ? Self.animationLimit : Self.spaceLimit))
      return
    }
    guard now >= limit else { return }
    dismiss()
    phase = .idle
  }

  private mutating func comeBack() -> Action {
    phase = .idle
    return .returnPage
  }

  private mutating func dismiss() {
    mustDismissPage = mustDismissPage || isRequested
    isRequested = false
  }
}
