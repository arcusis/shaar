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
    var browserIsKey = false
    var pageWindowIsOnActiveSpace = true
    var pageWindowIsDrawn = true
    /// The page has a video that would float when the user leaves it.
    var pageWouldFloat = false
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

  /// Where the user is while the page has a fullscreen Space of its own.
  private enum Place {
    case pageWindow
    /// The desktop with the browser window, and macOS draws that window.
    case browserWindow
    case elsewhere
    /// macOS reports a change of Space in parts, so this may still become any of the others.
    case unclear
  }

  enum Phase: Equatable {
    case idle
    case waiting(for: Obstacle, until: Instant)
    case inBrowserWindow
    case entering(since: Instant)
    case shown(native: Bool)
    /// The user left the page's window, and it is not clear yet whether for the browser window.
    case deciding(since: Instant)
    /// The user is somewhere else, and the page is still fullscreen in its own Space.
    case left
    case leaving(since: Instant)
    case returning(since: Instant)
  }

  static let animationLimit = Duration.seconds(3)
  static let spaceLimit = Duration.seconds(1)
  static let returnLimit = Duration.milliseconds(500)

  private(set) var phase = Phase.idle
  /// The page wants fullscreen.
  private(set) var isRequested = false
  private(set) var escapeArmed = false
  /// The page still says fullscreen, but the app has ended it.
  private var mustDismissPage = false

  /// The page is on its way into or out of its own window.
  var isMoving: Bool {
    switch phase {
    case .entering, .deciding, .leaving, .returning: true
    case .idle, .waiting, .inBrowserWindow, .shown, .left: false
    }
  }

  /// Turning to the browser window brings the page back there, so it is no departure and must not
  /// open the floating video. The answer is right before `next` has seen the same reports.
  func mayReturn(_ surroundings: Surroundings) -> Bool {
    switch (phase, Self.place(of: surroundings)) {
    case (.shown(native: true), .browserWindow), (.shown(native: true), .unclear): true
    case (.left, .browserWindow): true
    default: false
    }
  }

  private var isLeaving: Bool {
    if case .leaving = phase { return true }
    return false
  }

  var ownsPageWindow: Bool { isMoving || isShown }

  var isPresented: Bool { isShown || phase == .inBrowserWindow }

  private var isShown: Bool {
    switch phase {
    case .shown, .deciding, .left: true
    case .idle, .waiting, .inBrowserWindow, .entering, .leaving, .returning: false
    }
  }

  /// When to look again although macOS reports nothing.
  var deadline: Instant? {
    switch phase {
    case .idle, .inBrowserWindow, .shown, .left: nil
    case .waiting(_, until: let limit): limit
    case .entering(let since), .leaving(let since): since + Self.animationLimit
    case .deciding(let since): since + Self.spaceLimit
    case .returning(let since): since + Self.returnLimit
    }
  }

  mutating func request(_ requested: Bool) {
    if !requested { resetEscape() }
    isRequested = requested
    mustDismissPage = false
  }

  enum Escape: Equatable {
    case passThrough, passAndShowHint, exit
  }

  mutating func escape(keyboardLocked: Bool, isRepeat: Bool) -> Escape {
    guard isRequested, isShown, !isRepeat else { return .passThrough }
    if escapeArmed {
      resetEscape()
      return .exit
    }
    guard keyboardLocked else { return .passThrough }
    escapeArmed = true
    return .passAndShowHint
  }

  mutating func resetEscape() {
    escapeArmed = false
  }

  /// Evaluate before taking the return action. A timeout can rescue the page without proving
  /// that macOS has left its fullscreen Space. In that case decline the floating window.
  func canFloatAfterReturn(_ surroundings: Surroundings) -> Bool {
    let leftBothSpaces =
      !surroundings.pageWindowIsOnActiveSpace && !surroundings.browserIsOnActiveSpace
    return switch phase {
    case .shown(native: false): true
    case .shown, .deciding, .left: !surroundings.pageWindowIsOnActiveSpace
    case .leaving: leftBothSpaces
    case .returning:
      (surroundings.browserIsOnActiveSpace && surroundings.browserIsDrawn) || leftBothSpaces
    default: false
    }
  }

  /// The page window is already off the active Space, so a pending floating video must open or
  /// present on the destination Space before closing the page window triggers Space teardown.
  func canFloatBeforeReturn(_ surroundings: Surroundings) -> Bool {
    switch phase {
    case .shown(native: true), .deciding, .left:
      !surroundings.pageWindowIsOnActiveSpace
    case .leaving, .returning:
      !surroundings.pageWindowIsOnActiveSpace && !surroundings.browserIsOnActiveSpace
    default:
      false
    }
  }

  /// Keeps the page window open off-Space while a floating video opens on the destination Space,
  /// clearing any in-flight exit animation state so window presence can re-evaluate immediately.
  mutating func holdOffSpaceForFloatingVideo() {
    guard ownsPageWindow else { return }
    phase = .left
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
    case .shown(native: false):
      return isRequested ? nil : comeBack()
    case .shown, .deciding, .left:
      return isRequested ? follow(surroundings, now: now) : leave(surroundings, now: now)
    case .leaving(let since):
      let leftBothSpaces =
        !surroundings.pageWindowIsOnActiveSpace && !surroundings.browserIsOnActiveSpace
      return leftBothSpaces || now - since >= Self.animationLimit ? comeBack() : nil
    case .returning(let since):
      let isReady =
        (surroundings.browserIsDrawn && surroundings.browserIsOnActiveSpace)
        || (!surroundings.pageWindowIsOnActiveSpace && !surroundings.browserIsOnActiveSpace)
      return isReady || now - since >= Self.returnLimit ? comeBack() : nil
    }
  }

  private mutating func leave(_ surroundings: Surroundings, now: Instant) -> Action? {
    // Leaving a fullscreen Space that is not in front would pull the user back into it.
    guard surroundings.pageWindowIsOnActiveSpace else { return comeBack() }
    phase = .leaving(since: now)
    return .leaveNativeFullscreen
  }

  private mutating func follow(_ surroundings: Surroundings, now: Instant) -> Action? {
    switch Self.place(of: surroundings) {
    case .pageWindow: phase = .shown(native: true)
    case .elsewhere: phase = .left
    case .browserWindow:
      // Without a video the page stays fullscreen, and the browser window shows a placeholder.
      guard surroundings.pageWouldFloat else {
        phase = .left
        return nil
      }
      dismiss()
      return comeBack()
    case .unclear: waitForClarity(now: now)
    }
    return nil
  }

  private mutating func waitForClarity(now: Instant) {
    switch phase {
    case .shown: phase = .deciding(since: now)
    case .deciding(let since) where now - since >= Self.spaceLimit: phase = .left
    default: break
    }
  }

  private static func place(of surroundings: Surroundings) -> Place {
    if surroundings.pageWindowIsOnActiveSpace {
      return surroundings.pageWindowIsDrawn ? .pageWindow : .unclear
    }
    guard surroundings.browserIsOnActiveSpace else {
      return surroundings.browserIsKey ? .unclear : .elsewhere
    }
    return surroundings.browserIsDrawn ? .browserWindow : .unclear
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
    resetEscape()
    mustDismissPage = mustDismissPage || isRequested
    isRequested = false
  }
}
