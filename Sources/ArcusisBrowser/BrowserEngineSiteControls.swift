// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Security

extension PageReloadMode {
  var engineMode: ARCPageReloadMode {
    switch self {
    case .normal: .normal
    case .bypassingCache: .bypassingCache
    case .newRenderer: .newRenderer
    }
  }
}

private struct SiteControlFailure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = ShellL10n.string(message) }
}

extension BrowserEngine: SiteControlBackend {
  /// The selected live page of this window, if it can take site controls.
  var siteControlTarget: SiteControlTarget? {
    guard !isClosed, let store, let page = store.session.selectedPage,
      let profile = store.session.profileID(forTabID: page.tab.id),
      liveTabs.contains(page.tab.id),
      runtime.windowID(forTabID: page.tab.id.uuidString) == windowID
    else { return nil }
    return SiteControlTarget(tabID: page.tab.id, profileID: profile, url: page.tab.url)
  }

  func security(of target: SiteControlTarget) -> SiteSecurity {
    let info = runtime.securityInfo(
      forTabID: target.tabID.uuidString, profileID: target.profileID.uuidString)
    return SiteSecurity(engineLevel: info?["level"] as? String)
  }

  func permissionValues(for target: SiteControlTarget) async throws -> [SitePermission:
    SitePermissionValue]
  {
    let origin = try webOrigin(of: target)
    let settings = try await runtime.siteSettings(
      forOrigin: origin, profileID: target.profileID.uuidString)
    var values = SitePermissionValues.parse(settings)
    values[.autoPictureInPicture] = autoPictureInPictureValue(for: target)
    return values
  }

  func setPermission(_ permission: SitePermission, allowed: Bool, for target: SiteControlTarget)
    async throws
  {
    let origin = try webOrigin(of: target)
    guard let name = permission.engineSettingName else {
      store?.setAutomaticPictureInPicture(allowed, for: target.url, profileID: target.profileID)
      return
    }
    try await runtime.setSiteSetting(
      name, value: allowed ? "allow" : "block", origin: origin,
      profileID: target.profileID.uuidString)
    if permission == .notifications {
      if allowed {
        if siteControlTarget == target { notificationNoticeTab = target.tabID }
        Task { [weak self] in
          guard let self else { return }
          if await self.askForMacNotifications() { self.notificationNoticeTab = nil }
        }
      } else if notificationNoticeTab == target.tabID {
        notificationNoticeTab = nil
      }
    }
    if let kind = WebsitePermissionKind(rawValue: name) {
      events.notifySiteSettingsChanged(
        profileID: target.profileID.uuidString, origin: origin, kind: kind)
    }
  }

  func perform(_ action: SiteAction, for target: SiteControlTarget) async throws {
    guard siteControlTarget == target else {
      throw SiteControlFailure("This page can no longer be reloaded from here.")
    }
    let profile = target.profileID.uuidString
    switch action {
    case .reload: try reload(target, .normal)
    case .hardReload: try reload(target, .bypassingCache)
    case .clearCacheAndReload:
      try await webKitTabs.data.clear(.cache, of: target.profileID) {
        try await runtime.clearCache(forProfileID: profile)
      }
      try reload(target, .bypassingCache)
    case .clearCookiesAndReload:
      try await clearSite(.cookies, for: target) {
        try await runtime.clearCookies(forTabID: target.tabID.uuidString, profileID: profile)
      }
      try reload(target, .normal)
    case .clearSiteData:
      let origin = try storageOrigin(of: target)
      try await clearSite(.siteData, for: target) {
        try await runtime.clearCookies(forTabID: target.tabID.uuidString, profileID: profile)
        try await clearPageStorage(target, origin: origin)
      }
    case .restartPage: try reload(target, .newRenderer)
    case .openInWebKit: openSiteInWebKit(target)
    }
  }

  /// A site can also have data from pages that WebKit showed.
  private func clearSite(
    _ kind: WebKitDataKind, for target: SiteControlTarget, inChromium: () async throws -> Void
  ) async throws {
    guard let host = target.url.host(percentEncoded: false) else { return try await inChromium() }
    try await webKitTabs.data.clear(
      kind, of: target.profileID, site: host, inChromium: inChromium)
  }

  /// Private windows choose devices in the consent prompt only, so Site Controls offers none.
  var mediaDevices: MediaDeviceCatalog {
    guard let store, !store.isPrivate else { return .unavailable }
    return store.mediaDevices
  }

  func mediaDeviceChoice(for target: SiteControlTarget) -> MediaDeviceChoice {
    guard let store, let origin = target.origin else { return MediaDeviceChoice() }
    return store.mediaDeviceChoice(forOrigin: origin, profileID: target.profileID)
  }

  /// Saved per profile and site.
  func setMediaDevice(_ deviceID: String?, for kind: MediaCaptureKind, target: SiteControlTarget) {
    guard let store, !store.isPrivate, siteControlTarget == target, let origin = target.origin
    else { return }
    store.setMediaDevice(deviceID, for: kind, origin: origin, profileID: target.profileID)
  }

  /// The chain Chromium recorded for the selected tab's committed navigation.
  func certificateChain(for target: SiteControlTarget) async throws -> [SecCertificate] {
    guard siteControlTarget == target else {
      throw SiteControlFailure("This page has no certificate to show.")
    }
    let info = runtime.securityInfo(
      forTabID: target.tabID.uuidString, profileID: target.profileID.uuidString)
    guard let details = SiteCertificateChain.read(info) else {
      throw SiteControlFailure("This page has no certificate to show.")
    }
    return details.certificates
  }

  /// Clears the selected page's web storage. The browsing-data remover does not reply
  /// for a hidden probe page, and this page's storage is what site controls shows.
  /// The target is checked again here because the cookie clear before it is asynchronous, and the
  /// script refuses to run unless the tab still holds the target's origin.
  private func clearPageStorage(_ target: SiteControlTarget, origin: String) async throws {
    _ = try storageOrigin(of: target)
    let script = Self.pageStorageScript(origin: origin)
    guard await evaluatePageStorage(script, for: target) else {
      throw SiteControlFailure("Site data was not fully cleared.")
    }
  }

  /// Use the developer model to await the promise and reject replies from a stale document.
  private func evaluatePageStorage(_ script: String, for target: SiteControlTarget) async -> Bool {
    guard runtime is ARCShaarRuntime else {
      // The fallback runtime returns the JSON text of the result.
      return await runtime.evaluate(inTabID: target.tabID.uuidString, script: script) == "true"
    }
    guard
      let reply = try? await developerModel(for: target).call(
        "Runtime.evaluate",
        params: ["expression": script, "returnByValue": true, "awaitPromise": true]),
      reply["exceptionDetails"] == nil,
      let remote = reply["result"] as? [String: Any],
      remote["type"] as? String == "boolean"
    else { return false }
    return Self.pageStorageWasCleared(remote["value"])
  }

  /// Refuse a different origin. Cache-only reloads leave Web Storage and IndexedDB intact.
  nonisolated static func pageStorageScript(origin: String, cachesOnly: Bool = false) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let literal = (try? encoder.encode(origin)).flatMap { String(data: $0, encoding: .utf8) }
    let storage =
      cachesOnly
      ? ""
      : """
      async () => localStorage.clear(),
      async () => sessionStorage.clear(),
      async () => {
        if (typeof indexedDB === "undefined" || !indexedDB.databases) return;
        const databases = await indexedDB.databases();
        return settle(databases.filter(db => db?.name).map(db => () => new Promise(resolve => {
          const request = indexedDB.deleteDatabase(db.name);
          let blocked;
          const timeout = setTimeout(() => finish(false), 2000);
          function finish(success) {
            clearTimeout(timeout);
            clearTimeout(blocked);
            resolve(success);
          }
          request.onsuccess = () => finish(true);
          request.onerror = () => finish(false);
          request.onblocked = () => {
            clearTimeout(blocked);
            blocked = setTimeout(() => finish(false), 250);
          };
        })));
      },
      """
    return """
      location.origin===\(literal ?? "null")&&(async () => {
        async function settle(jobs) {
          const results = await Promise.allSettled(jobs.map(async job => await job()));
          return results.every(r => r.status === 'fulfilled' && r.value !== false);
        }
        // Unregister workers before deleting their caches.
        const workers = await settle([async () => {
          if (!navigator.serviceWorker?.getRegistrations) return;
          const registrations = await navigator.serviceWorker.getRegistrations();
          return settle(registrations.map(registration => () => registration.unregister()));
        }]);
        const cleared = await settle([
          \(storage)
          async () => {
            if (!globalThis.caches?.keys) return;
            const names = await caches.keys();
            return settle(names.map(name => () => caches.delete(name)));
          }
        ]);
        const ok = workers && cleared;
        return ok;
      })()
      """
  }

  /// Only the script's own `true` counts. No result means it did not run, `false` means the origin
  /// guard refused it, and anything else is an unexpected reply that must not pass as success.
  nonisolated static func pageStorageWasCleared(_ result: Any?) -> Bool {
    guard let value = result as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
      return false
    }
    return value.boolValue
  }

  /// The origin whose storage may be cleared. Checked before any data is removed, so a page that
  /// changed or has no web origin loses nothing.
  private func storageOrigin(of target: SiteControlTarget) throws -> String {
    guard siteControlTarget == target, let origin = target.origin else {
      throw SiteControlFailure("This page can no longer be reloaded from here.")
    }
    return origin
  }

  /// Reloads through the store so renderer-failure state and stale-target checks stay shared.
  private func reload(_ target: SiteControlTarget, _ mode: PageReloadMode) throws {
    guard siteControlTarget == target, store?.reloadCurrentPage(mode) == true else {
      throw SiteControlFailure("This page can no longer be reloaded from here.")
    }
  }

  private func webOrigin(of target: SiteControlTarget) throws -> String {
    guard siteControlTarget == target else {
      throw SiteControlFailure("This page can no longer be reloaded from here.")
    }
    guard let origin = target.origin else {
      throw SiteControlFailure("Site controls are available for web pages only.")
    }
    return origin
  }

  private func autoPictureInPictureValue(for target: SiteControlTarget) -> SitePermissionValue {
    let allowed =
      store?.automaticPictureInPictureAllowed(for: target.url, profileID: target.profileID) ?? true
    return allowed ? .allow : .block
  }
}
