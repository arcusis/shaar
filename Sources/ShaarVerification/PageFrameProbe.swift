// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Checks when the selected page draws. The engine stops a page whose window is not on
/// screen, and every window of this harness is hidden, so a frame needs a visibility hold.
@MainActor
struct PageFrameProbe {
  struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  private struct PageState {
    let visibility: String
    let drew: Bool
  }

  let renderer: any RendererVisibility
  let evaluate: (_ tabID: String, _ script: String) async throws -> Any
  var limit: Duration = .seconds(5)
  var quietTime: Duration = .milliseconds(500)

  /// The page reports that it is hidden and leaves a requested frame undrawn.
  func expectNoFrameWhileHidden(_ tabID: String) async throws {
    let last = try await poll(tabID, token: "") { $0.visibility == "hidden" }
    guard last.visibility == "hidden" else {
      throw Failure("Page in a hidden window reports that it is \(last.visibility).")
    }
    let token = try await requestFrame(tabID)
    try await Task.sleep(for: quietTime)
    let state = try await read(tabID, token: token)
    guard state.visibility == "hidden", !state.drew else {
      throw Failure(
        "Page in a hidden window still draws; visibility=\(state.visibility), drew=\(state.drew).")
    }
  }

  /// The page draws while its window counts as visible. Returns the seconds until its frame.
  func waitForFrameWhileShown(_ tabID: String) async throws -> TimeInterval {
    try await ProfileOnboardingProbe.withRendererVisible(renderer, tabID: tabID) { _ in
      let start = ProcessInfo.processInfo.systemUptime
      let token = try await requestFrame(tabID)
      let last = try await poll(tabID, token: token) { $0.drew && $0.visibility == "visible" }
      guard last.drew, last.visibility == "visible" else {
        throw Failure(
          "Selected tab did not acknowledge its next animation frame; "
            + "visibility=\(last.visibility), drew=\(last.drew).")
      }
      return ProcessInfo.processInfo.systemUptime - start
    }
  }

  private func requestFrame(_ tabID: String) async throws -> String {
    let token = UUID().uuidString
    let scheduled = try await evaluate(
      tabID,
      "(()=>{requestAnimationFrame(()=>{window.__arcusisProbePaint='\(token)'});return true})()")
    guard scheduled as? Bool == true else {
      throw Failure("Selected tab did not schedule its next animation frame.")
    }
    return token
  }

  private func read(_ tabID: String, token: String) async throws -> PageState {
    let value = try await evaluate(
      tabID,
      "({visibility:document.visibilityState,drew:window.__arcusisProbePaint==='\(token)'})")
    guard let state = value as? [String: Any], let visibility = state["visibility"] as? String,
      let drew = state["drew"] as? Bool
    else { throw Failure("Selected tab did not report whether it is visible.") }
    return PageState(visibility: visibility, drew: drew)
  }

  /// Reads the page until it is `ready` or the limit is over. Returns the last state.
  private func poll(
    _ tabID: String, token: String, until ready: (PageState) -> Bool
  ) async throws -> PageState {
    let deadline = ContinuousClock.now.advanced(by: limit)
    var state = try await read(tabID, token: token)
    while !ready(state), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(1))
      state = try await read(tabID, token: token)
    }
    return state
  }
}
