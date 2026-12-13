// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import ChromiumBridgeVerification
import Foundation
import ShaarEngineABI

@testable import ArcusisBrowser

/// Global extension storage checks. They need a staged engine with ABI minor 20 and two hidden
/// profiles, so only the engine probe run executes them.
extension ExtensionProbe {
  /// A profile-only extension keeps its own `chrome.storage`; promoting it to global shares
  /// `local` and `session` storage across regular profiles; demoting it separates them again, and
  /// every profile that has the extension keeps the shared values it had at that moment.
  /// Returns the last popup so the caller can check that dismissing closes it.
  func checkGlobalSharing(spaces: [BrowserSpace], extensionID: String) async throws
    -> String?
  {
    let (profileA, profileB) = (spaces[0].profileID, spaces[1].profileID)
    let adapter = ShaarExtensionsAdapter(shaar: ShaarRuntimeExtensionsTransport(runtime: runtime))
    let token = UUID().uuidString.lowercased()
    let localKey = "arcusis-shared-local-\(token)"
    let sessionKey = "arcusis-shared-session-\(token)"
    let fromA = "from-profile-a"
    let fromB = "from-profile-b"

    var popup = try await openPopup(spaces[0])
    try await sharedWrite(popup, area: "local", key: localKey, value: fromA)
    popup = try await openPopup(spaces[1])
    let isolated = try await sharedRead(popup, area: "local", key: localKey)
    try expect(
      isolated == nil,
      "a profile-only extension does not share chrome.storage.local across profiles"
    )

    popup = try await openPopup(spaces[0])
    do {
      try await adapter.setGlobalExtensions(
        profileID: profileA, change: .promote(extensionID), ids: [extensionID])
    } catch ShaarExtensionsAdapterError.unsupportedEngine {
      checks.append("engine without global extension storage keeps every extension per profile")
      return popup.id
    }
    checks.append("promoting from profile A seeds shared storage and marks the extension global")

    popup = try await openPopup(spaces[1])
    let seeded = try await sharedRead(popup, area: "local", key: localKey)
    try expect(
      seeded == fromA, "profile B reads the value profile A stored before the extension was global")
    try await sharedWrite(popup, area: "local", key: localKey, value: fromB)
    try await sharedWrite(popup, area: "session", key: sessionKey, value: fromB)

    popup = try await openPopup(spaces[0])
    let localInA = try await sharedRead(popup, area: "local", key: localKey)
    let sessionInA = try await sharedRead(popup, area: "session", key: sessionKey)
    try expect(
      localInA == fromB && sessionInA == fromB,
      "a global extension's local and session writes in profile B are visible in profile A")
    let changes = try await command(popup.id, message: ["action": "shared-changes"])
    let seen = (changes["changes"] as? [[String: Any]] ?? []).filter {
      $0["key"] as? String == localKey && $0["newValue"] as? String == fromB
    }
    try expect(
      !seen.isEmpty, "profile B's write fires storage.onChanged in profile A's extension instance")

    popup = try await openPopup(spaces[1])
    try await sharedWrite(popup, area: "local", key: localKey, value: fromA)
    try await sharedRemove(popup, area: "session", key: sessionKey)
    try await adapter.setGlobalExtensions(
      profileID: profileA, change: .demote(extensionID), ids: [String]())
    checks.append("demoting copies shared storage into each profile with the extension")

    popup = try await openPopup(spaces[0])
    let keptInA = try await sharedRead(popup, area: "local", key: localKey)
    try expect(
      keptInA == fromA, "profile A keeps the shared values in its own storage after demote")
    popup = try await openPopup(spaces[1])
    let keptInB = try await sharedRead(popup, area: "local", key: localKey)
    try expect(
      keptInB == fromA, "after demote profile B keeps the shared sign-in in its own storage")
    popup = try await openPopup(spaces[0])
    try await sharedWrite(popup, area: "local", key: localKey, value: "a-only-after-demote")
    popup = try await openPopup(spaces[1])
    let separateInB = try await sharedRead(popup, area: "local", key: localKey)
    try expect(
      separateInB == fromA,
      "after demote profile B is separate again and never sees profile A's later write")
    // Demote gave profile B the shared account; later phases expect its own fixture account.
    _ = try await command(popup.id, message: ["action": "set", "account": "beta"])
    popup = try await openPopup(spaces[0])
    try await sharedRemove(popup, area: "local", key: localKey)
    return popup.id
  }

  func openPopup(_ space: BrowserSpace) async throws -> ExtensionPopupContext {
    let tab = space.selectedTabID!.uuidString
    store.perform(.space(space.id))
    try await waitForContentScript(tab)
    engine.refreshExtensions()
    guard let extensionID = ProbeExtensionFixture.accountIsolationID else {
      throw ExtensionProbeFailure("The extension fixture ID is not recorded.")
    }
    engine.executeExtension(extensionID)
    let popup = try await waitForExtensionPopup()
    attachHiddenPopup(popup.id)
    _ = try await waitForPopup(popup.id, expression: "window.probeState")
    return popup
  }

  func sharedWrite(
    _ popup: ExtensionPopupContext, area: String, key: String, value: String
  ) async throws {
    let reply = try await command(
      popup.id, message: ["action": "shared-write", "area": area, "key": key, "value": value])
    try expect(reply["written"] as? Bool == true && reply["error"] == nil, "writes \(area) \(key)")
  }

  func sharedRemove(_ popup: ExtensionPopupContext, area: String, key: String)
    async throws
  {
    let reply = try await command(
      popup.id, message: ["action": "shared-remove", "area": area, "key": key])
    try expect(reply["removed"] as? Bool == true && reply["error"] == nil, "removes \(area) \(key)")
  }

  func sharedRead(_ popup: ExtensionPopupContext, area: String, key: String)
    async throws -> String?
  {
    let reply = try await command(
      popup.id, message: ["action": "shared-read", "area": area, "key": key])
    try expect(reply["error"] == nil, "reads \(area) \(key)")
    return reply["value"] as? String
  }
}
