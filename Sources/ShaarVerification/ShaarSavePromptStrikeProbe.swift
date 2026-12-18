// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation

@testable import ArcusisBrowser

/// The address-strike scenario (#3907). It needs an engine with ABI minor 22, so unit tests
/// cannot run it; `ShaarSavePromptStrikeRounds` holds its testable configuration.
extension ShaarSavePromptProbe {
  /// Offers ended without a choice must leave the site's address offers in place (#3907), and
  /// three "Not now" answers must still block the next one as Chromium does.
  static func addressStrikes(
    context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL
  ) async -> [String: Any] {
    let defaults = UserDefaults.standard
    let key = SavePromptPreferences.cardsAndAddressesKey
    defer { defaults.removeObject(forKey: key) }
    var rounds: [[String: Any]] = []
    defaults.set(false, forKey: key)
    for round in ShaarSavePromptStrikeRounds.ignored {
      rounds.append(
        await ignoredAddressRound(round, context: context, runtime: runtime, base: base))
    }
    defaults.set(true, forKey: key)
    for round in ShaarSavePromptStrikeRounds.declined {
      rounds.append(
        await declinedAddressRound(round, context: context, runtime: runtime, base: base))
    }
    rounds.append(
      await blockedAddressRound(
        ShaarSavePromptStrikeRounds.blocked, context: context, runtime: runtime, base: base))
    hideWindows()
    return [
      "name": "address-strikes",
      "passed": rounds.allSatisfy { $0["passed"] as? Bool == true },
      "rounds": rounds,
      "renderSurfacePresentedSafely": rounds.allSatisfy {
        $0["renderSurfacePresentedSafely"] as? Bool == true
      },
      "renderFrameCaptured": rounds.allSatisfy { $0["renderFrameCaptured"] as? Bool == true },
      "renderSurfaceOrderedOut": rounds.allSatisfy {
        $0["renderSurfaceOrderedOut"] as? Bool == true
      },
    ]
  }

  /// The setting is off, so the window ends the offer without showing it.
  static func ignoredAddressRound(
    _ round: Int, context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL
  ) async -> [String: Any] {
    let declinedBefore = context.engine.declinedSavePromptCount
    var submission = ShaarSavePromptSubmission()
    let surface = await submit(
      base.appending(path: "address"),
      fields: ShaarSavePromptStrikeRounds.addressFields(round: round),
      context: context, runtime: runtime, into: &submission)
    let ignored =
      submission.submitted
      ? await waitForDeclined(.address, after: declinedBefore, in: context) : false
    let noPanel = ignored ? await waitForNoPrompt(in: context, duration: .seconds(1)) : false
    submission.surfaceOrderedOut = surface?.orderOutAndRestore() ?? false
    hideWindows()
    return [
      "round": round, "expected": "ignored", "ignored": ignored, "noPanel": noPanel,
      "passed": submission.submitted && ignored && noPanel && submission.surfaceOrderedOut,
    ].merging(submission.json) { current, _ in current }
  }

  /// The offer appears even after the ignored rounds, and "Not now" declines it.
  static func declinedAddressRound(
    _ round: Int, context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL
  ) async -> [String: Any] {
    var submission = ShaarSavePromptSubmission()
    let surface = await submit(
      base.appending(path: "address"),
      fields: ShaarSavePromptStrikeRounds.addressFields(round: round),
      context: context, runtime: runtime, into: &submission)
    let prompt = submission.submitted ? await waitForPrompt(in: context, kind: .address) : nil
    let actionSent = prompt != nil && click(ShaarSavePromptPanel.dismissIdentifier)
    let cleared = actionSent ? await waitForCleared(in: context) : false
    submission.surfaceOrderedOut = surface?.orderOutAndRestore() ?? false
    hideWindows()
    return [
      "round": round, "expected": "offered", "prompt": prompt?.kind.rawValue ?? "",
      "decision": SavePromptRequest.Decision.dismiss.rawValue, "decisionSent": actionSent,
      "cleared": cleared,
      "passed": submission.submitted && prompt?.kind == .address && actionSent && cleared
        && submission.surfaceOrderedOut,
    ].merging(submission.json) { current, _ in current }
  }

  /// Three declines block new address offers on the site, so this one never arrives.
  static func blockedAddressRound(
    _ round: Int, context: NativeBrowserContext, runtime: ARCShaarRuntime, base: URL
  ) async -> [String: Any] {
    var submission = ShaarSavePromptSubmission()
    let surface = await submit(
      base.appending(path: "address"),
      fields: ShaarSavePromptStrikeRounds.addressFields(round: round),
      context: context, runtime: runtime, into: &submission)
    let noPrompt =
      submission.submitted ? await waitForNoPrompt(in: context, duration: .seconds(5)) : false
    submission.surfaceOrderedOut = surface?.orderOutAndRestore() ?? false
    hideWindows()
    return [
      "round": round, "expected": "blocked", "noPrompt": noPrompt,
      "passed": submission.submitted && noPrompt && submission.surfaceOrderedOut,
    ].merging(submission.json) { current, _ in current }
  }
}
