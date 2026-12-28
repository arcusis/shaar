// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import ChromiumBridge
import Foundation
import Observation

@MainActor
protocol ProfileSettingsBackend {
  func loadProfile(_ id: UUID) async throws
  func clearSiteData(_ id: UUID) async throws
  func clearCache(_ id: UUID) async throws
  func permissionOrigins(_ id: UUID) async throws -> [String]
  func permissions(_ id: UUID, origin: String) async throws -> [String: NSDictionary]
  func resetPermissions(_ id: UUID, origin: String) async throws
  func thirdPartyCookiesBlocked(_ id: UUID) -> Bool?
  func thirdPartyCookiesManaged(_ id: UUID) -> Bool
  func setThirdPartyCookiesBlocked(_ blocked: Bool, profileID: UUID) async throws
  func deleteProfile(_ id: UUID) async throws
}

extension ProfileSettingsBackend {
  func thirdPartyCookiesManaged(_ id: UUID) -> Bool { false }
}

extension ARCChromiumRuntime {
  /// Loads a profile after applying the stored HTTPS-only choice.
  /// Settings and the browsing engine share this path. Nil leaves a stored value unchanged.
  func loadProfileID(
    _ profileID: UUID, httpsOnly enabled: Bool?, completion: @escaping @Sendable (Error?) -> Void
  ) {
    if let enabled, let shaar = self as? ARCShaarRuntime {
      _ = shaar.setHttpsOnlyModeEnabled(enabled, forProfileID: profileID.uuidString)
    }
    loadProfileID(profileID.uuidString, completion: completion)
  }
}

@MainActor
struct EngineProfileSettings: ProfileSettingsBackend {
  let runtime: ARCChromiumRuntime
  let httpsOnlyMode: (UUID) -> Bool?
  var webKitData = WebKitProfileData()

  func loadProfile(_ id: UUID) async throws {
    try await ProfileSettingsCallback.run { completion in
      runtime.loadProfileID(id, httpsOnly: httpsOnlyMode(id)) { error in
        if let error {
          completion(.failure(error))
        } else {
          completion(.success(()))
        }
      }
    }
    if let shaar = runtime as? ARCShaarRuntime {
      try await ProfileSettingsCallback.run { completion in
        shaar.refreshThirdPartyCookiePolicy(forProfileID: id.uuidString) {
          completion(.success(()))
        }
      }
    }
  }
  func clearSiteData(_ id: UUID) async throws {
    try await webKitData.clear(.siteData, of: id) {
      try await runtime.clearProfileSiteData(forProfileID: id.uuidString)
    }
  }
  func clearCache(_ id: UUID) async throws {
    try await webKitData.clear(.cache, of: id) {
      try await runtime.clearCache(forProfileID: id.uuidString)
    }
  }
  func permissionOrigins(_ id: UUID) async throws -> [String] {
    try await runtime.sitePermissionOrigins(forProfileID: id.uuidString)
  }
  func permissions(_ id: UUID, origin: String) async throws -> [String: NSDictionary] {
    try await runtime.siteSettings(forOrigin: origin, profileID: id.uuidString)
      .mapValues { $0 as NSDictionary }
  }
  func resetPermissions(_ id: UUID, origin: String) async throws {
    try await runtime.resetSitePermissions(forOrigin: origin, profileID: id.uuidString)
    runtime.onSiteSettingsChanged?(id.uuidString)
  }
  func thirdPartyCookiesBlocked(_ id: UUID) -> Bool? {
    runtime.thirdPartyCookiesBlocked(forProfileID: id.uuidString)?.boolValue
  }
  func thirdPartyCookiesManaged(_ id: UUID) -> Bool {
    (runtime as? ARCShaarRuntime)?.thirdPartyCookiesManaged(forProfileID: id.uuidString)?.boolValue
      ?? false
  }
  func setThirdPartyCookiesBlocked(_ blocked: Bool, profileID: UUID) async throws {
    try await runtime.setThirdPartyCookiesBlocked(blocked, profileID: profileID.uuidString)
  }
  func deleteProfile(_ id: UUID) async throws {
    try await runtime.deleteEngineProfileID(id.uuidString)
  }
}

private enum ProfileSettingsCallback {
  typealias Completion = @Sendable (Result<Void, any Error>) -> Void
  typealias Start = @MainActor (@escaping Completion) -> Void

  @MainActor
  static func run(_ start: Start) async throws {
    let gate = CancellableContinuation<Void, any Error>()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        gate.install(continuation)
        guard !Task.isCancelled else {
          gate.resume(throwing: CancellationError())
          return
        }
        start { gate.resume(with: $0) }
      }
    } onCancel: {
      gate.resume(throwing: CancellationError())
    }
  }
}

enum ProfilePermissionDataError: LocalizedError {
  case invalidException

  var errorDescription: String? { description(language: .currentLaunchLanguage) }

  func description(language: BrowserLanguage) -> String {
    BrowserLocalization.string(
      "The engine returned invalid site permission data.", table: "Settings", language: language)
  }
}

struct ProfileSitePermission: Identifiable, Equatable {
  let id: String
  let value: SitePermissionValue

  var title: String {
    if let permission = SitePermission(rawValue: id) { return permission.title }
    switch id {
    case "autoplay": return SettingsL10n.string("Autoplay")
    case "javascript": return "JavaScript"
    case "images": return SettingsL10n.string("Images")
    case "clipboard": return SettingsL10n.string("Clipboard")
    case "automaticDownloads": return SettingsL10n.string("Automatic Downloads")
    case "cookies": return SettingsL10n.string("Cookies")
    case "midi": return "MIDI"
    case "protocolHandlers": return SettingsL10n.string("Protocol Handlers")
    case "sensors": return SettingsL10n.string("Sensors")
    case "windowManagement": return SettingsL10n.string("Window Management")
    case "localFonts": return SettingsL10n.string("Local Fonts")
    case "idleDetection": return SettingsL10n.string("Idle Detection")
    case "storageAccess": return SettingsL10n.string("Storage Access")
    case "fileSystem": return SettingsL10n.string("File System")
    case "keyboardLock": return SettingsL10n.string("Keyboard Lock")
    case "pointerLock": return SettingsL10n.string("Pointer Lock")
    case "cameraPanTiltZoom": return SettingsL10n.string("Camera Pan, Tilt and Zoom")
    default: return id
    }
  }

  var valueLabel: String {
    switch value {
    case .allow: SettingsL10n.string("Allowed")
    case .block: SettingsL10n.string("Blocked")
    case .ask: SettingsL10n.string("Ask")
    }
  }

  static func exceptions(_ settings: [String: NSDictionary]) throws -> [Self] {
    try settings.sorted { $0.key < $1.key }.compactMap { name, entry in
      guard let isDefault = entry["isDefault"] as? Bool else {
        throw ProfilePermissionDataError.invalidException
      }
      if isDefault { return nil }
      guard let rawValue = entry["value"] as? String,
        let value = SitePermissionValue(rawValue: rawValue)
      else { throw ProfilePermissionDataError.invalidException }
      return Self(id: name, value: value)
    }
  }
}

struct ProfilePermissionSite: Identifiable, Equatable {
  let id: String
  let permissions: [ProfileSitePermission]
}

/// One immutable profile identity per pane prevents late completions crossing profile selection.
///
/// Each part works on its own. Reading the permissions of many websites takes a while, and nobody
/// has to wait for that to clear the cache.
@MainActor @Observable
final class ProfilePrivacyModel {
  enum Part: CaseIterable { case websiteData, cookies, permissions }

  enum Outcome: Equatable {
    case done(String)
    case failed(String)

    var text: String {
      switch self {
      case .done(let text), .failed(let text): text
      }
    }

    var isFailure: Bool {
      if case .failed = self { true } else { false }
    }
  }

  let profileID: UUID
  private let backend: any ProfileSettingsBackend
  private(set) var sites: [ProfilePermissionSite] = []
  private(set) var cookiesBlocked: Bool?
  private(set) var cookiesManaged = false
  private(set) var loaded = false
  /// What each part does now, for the user.
  private(set) var progress: [Part: String] = [:]
  /// How the last action of each part ended.
  private(set) var outcomes: [Part: Outcome] = [:]
  private var latest: Part?

  var busy: Bool { !progress.isEmpty }
  var busyMessage: String? { Part.allCases.lazy.compactMap { self.progress[$0] }.first }

  private var latestOutcome: Outcome? { latest.flatMap { outcomes[$0] } }
  /// How the action that was started last ended.
  var failure: String? { latestOutcome?.isFailure == true ? latestOutcome?.text : nil }
  var message: String? { latestOutcome?.isFailure == false ? latestOutcome?.text : nil }

  static func resetPermissionsMessage(
    origin: String, language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.format(
      "Site permissions for %@ reset to defaults.", table: "Settings", language: language,
      arguments: [.string(origin)])
  }

  init(profileID: UUID, backend: any ProfileSettingsBackend) {
    self.profileID = profileID
    self.backend = backend
  }

  func load() async {
    await run(
      .permissions, progressMessage: "Loading site permissions…",
      failureMessage: "Could not load profile privacy settings. Try again."
    ) {
      try await self.backend.loadProfile(self.profileID)
      try Task.checkCancellation()
      self.readCookiePolicy()
      try await self.refreshPermissions()
      try Task.checkCancellation()
      self.loaded = true
      return nil
    }
  }

  func clear(siteData: Bool) async {
    await run(
      .websiteData, progressMessage: siteData ? "Clearing site data…" : "Clearing cache…",
      failureMessage: "Could not clear this profile's data. Try again."
    ) {
      try await self.backend.loadProfile(self.profileID)
      try Task.checkCancellation()
      if siteData {
        try await self.backend.clearSiteData(self.profileID)
      } else {
        try await self.backend.clearCache(self.profileID)
      }
      try Task.checkCancellation()
      return .done(SettingsL10n.string(siteData ? "Site data cleared." : "Cache cleared."))
    }
  }

  func resetPermissions(origin: String) async {
    guard sites.contains(where: { $0.id == origin }) else { return }
    await run(
      .permissions, progressMessage: "Resetting site permissions…",
      failureMessage: "Could not reset site permissions. Try again."
    ) {
      try await self.backend.loadProfile(self.profileID)
      try Task.checkCancellation()
      try await self.backend.resetPermissions(self.profileID, origin: origin)
      try Task.checkCancellation()
      try await self.refreshPermissions()
      try Task.checkCancellation()
      return .done(Self.resetPermissionsMessage(origin: origin))
    }
  }

  func setCookiesBlocked(_ blocked: Bool) async {
    guard cookiesBlocked != nil, !cookiesManaged else { return }
    await run(
      .cookies, progressMessage: "Updating third-party cookie setting…",
      failureMessage: "Could not update the third-party cookie setting. Try again."
    ) {
      try await self.backend.setThirdPartyCookiesBlocked(blocked, profileID: self.profileID)
      try Task.checkCancellation()
      self.readCookiePolicy()
      guard self.cookiesBlocked != blocked else { return nil }
      return .failed(
        SettingsL10n.string(
          "This engine cannot read or change the third-party cookie policy. Your cookie policy has not been changed."
        ))
    }
  }

  private func readCookiePolicy() {
    cookiesBlocked = backend.thirdPartyCookiesBlocked(profileID)
    cookiesManaged = backend.thirdPartyCookiesManaged(profileID)
  }

  private func refreshPermissions() async throws {
    let origins = try await backend.permissionOrigins(profileID)
    try Task.checkCancellation()
    var result: [ProfilePermissionSite] = []
    for origin in Set(origins).sorted() {
      let settings = try await backend.permissions(profileID, origin: origin)
      try Task.checkCancellation()
      let permissions = try ProfileSitePermission.exceptions(settings)
      if !permissions.isEmpty { result.append(.init(id: origin, permissions: permissions)) }
    }
    sites = result
  }

  /// One action at a time in each part.
  private func run(
    _ part: Part, progressMessage: String, failureMessage: String,
    _ operation: () async throws -> Outcome?
  ) async {
    guard progress[part] == nil else { return }
    latest = part
    progress[part] = SettingsL10n.string(progressMessage)
    outcomes[part] = nil
    defer { progress[part] = nil }
    do {
      let outcome = try await operation()
      guard !Task.isCancelled else { return }
      outcomes[part] = outcome
    } catch is CancellationError {
      return
    } catch {
      guard !Task.isCancelled else { return }
      let saysWhy = error is ProfilePermissionDataError || error is ARCDataClearingError
      outcomes[part] = .failed(
        saysWhy ? error.localizedDescription : SettingsL10n.string(failureMessage))
    }
  }
}
