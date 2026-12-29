// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import BrowserTestSupport
import ChromiumBridge
import Foundation
import Observation
import Testing

@testable import ArcusisBrowser

/// A sign-in for a profile that was never created must leave nothing on the disk.
@Suite @MainActor
struct UnsavedProfileDataTests {
  private let id = UUID()

  @Test func theEngineAndTheDiskForgetTheProfile() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let folder = try fixture.signIn(id)
    fixture.data.note(id)
    await fixture.data.delete(id)

    #expect(fixture.engine.loaded == [id] && fixture.engine.deleted == [id])
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    #expect(fixture.data.noted.isEmpty)
  }

  /// The sign-in windows need a moment to close, and until then the engine refuses.
  @Test func aRefusalOfTheEngineIsTriedAgain() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    fixture.engine.refusals = 3
    fixture.data.note(id)
    await fixture.data.delete(id)
    #expect(fixture.engine.deleted == [id] && fixture.data.noted.isEmpty)
  }

  @Test func whatCannotBeDeletedNowIsLeftForTheNextStart() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let folder = try fixture.signIn(id)
    fixture.engine.refusals = .max
    fixture.data.note(id)
    await fixture.data.delete(id)
    #expect(fixture.data.noted == [id] && FileManager.default.fileExists(atPath: folder.path))

    let next = try Fixture(continuing: fixture)
    await next.data.deleteLeftBehind(savedProfiles: [UUID()])
    #expect(next.engine.deleted == [id] && next.data.noted.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
  }

  /// A crash right after the profile was saved can leave the note behind.
  @Test func aProfileThatWasSavedKeepsItsData() async throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let folder = try fixture.signIn(id)
    fixture.data.note(id)
    await fixture.data.deleteLeftBehind(savedProfiles: [id])
    #expect(fixture.engine.deleted.isEmpty && fixture.data.noted.isEmpty)
    #expect(FileManager.default.fileExists(atPath: folder.path))
  }

  // MARK: - In the app

  @Test func cancellingNewProfileAfterASignInDeletesItsData() async throws {
    let fixture = try HostFixture()
    defer { fixture.cleanUp() }
    let model = try fixture.startNewProfile()
    model.connect(.google)
    #expect(fixture.host.accountSignIns.values.map(\.profileID) == [model.profileID])
    #expect(fixture.host.unsavedProfiles?.noted == [model.profileID])
    model.cancel()

    #expect(fixture.host.accountSignIns.isEmpty && fixture.host.profileOnboarding == nil)
    #expect(await eventually { fixture.host.unsavedProfiles?.noted.isEmpty == true })
    #expect(fixture.runtime.deletedProfiles == [model.profileID])
    #expect(await eventually { fixture.removedStores == [model.profileID] })
  }

  @Test func cancellingWithoutASignInHasNothingToDelete() throws {
    let fixture = try HostFixture()
    defer { fixture.cleanUp() }
    let model = try fixture.startNewProfile()
    model.cancel()
    #expect(model.outcome == .cancelled(leavesData: false))
    #expect(fixture.host.unsavedProfiles?.noted.isEmpty == true)
    #expect(fixture.runtime.deletedProfiles.isEmpty && fixture.removedStores.isEmpty)
  }

  @Test func aCreatedProfileKeepsItsData() throws {
    let fixture = try HostFixture()
    defer { fixture.cleanUp() }
    let model = try fixture.startNewProfile()
    model.connect(.google)
    try #require(fixture.host.accountSignIns.values.first).cancel()
    model.continueToNext()
    #expect(model.outcome == .created(model.profileID))
    #expect(fixture.host.unsavedProfiles?.noted.isEmpty == true)
    #expect(fixture.runtime.deletedProfiles.isEmpty)
  }
}

/// A hidden app with an engine that only counts what it deletes.
@MainActor
private final class HostFixture {
  let runtime = DeletingRuntime()
  let preferences = BrowserPreferencesStore()
  let host: NativeBrowserHost
  private var seenStores: Set<UUID> = []
  private var isObserving = true

  var removedStores: Set<UUID> { seenStores.union(preferences.webKit.storesToRemove) }

  init() throws {
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
      preferences: preferences, presentation: .hiddenProbe, usesPrimaryWindow: false,
      keyWindow: { nil })
    observeRemovedStores()
    try host.restore()
  }

  private func observeRemovedStores() {
    guard isObserving else { return }
    withObservationTracking {
      seenStores.formUnion(preferences.webKit.storesToRemove)
    } onChange: {
      Task { @MainActor [weak self] in self?.observeRemovedStores() }
    }
  }

  func startNewProfile() throws -> ProfileOnboardingModel {
    host.presentNewProfile()
    let model = try #require(host.profileOnboarding?.model)
    model.name = "Work"
    model.continueToNext()
    return model
  }

  func cleanUp() {
    isObserving = false
    host.detach()
    for window in runtime.windows.values { window.close() }
  }
}

private final class DeletingRuntime: ARCShaarRuntime, @unchecked Sendable {
  private(set) var windows: [String: NSWindow] = [:]
  private(set) var deletedProfiles: [UUID] = []

  override func loadProfileID(_ profileID: String, completion: @escaping (Error?) -> Void) {
    completion(nil)
  }
  override func createWindowID(_ windowID: String) throws {
    MainActor.assumeIsolated {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled, .closable], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      windows[windowID] = window
    }
  }
  override func closeWindowID(_ windowID: String) -> Bool { true }
  override func isWindowOpenID(_ windowID: String) -> Bool { windows[windowID] != nil }
  override func window(forID windowID: String) -> NSWindow? { windows[windowID] }
  override func hostView(forWindowID windowID: String) -> NSView? {
    MainActor.assumeIsolated { windows[windowID]?.contentView }
  }
  @objc(shaarDeleteProfileID:completion:)
  func interceptShaarDeleteProfileID(
    _ profileID: String, completion: ((Error?) -> Void)?
  ) -> Bool {
    if let id = UUID(uuidString: profileID) { deletedProfiles.append(id) }
    completion?(nil)
    return true
  }
}

@MainActor
private final class Fixture {
  let engine = EngineStub()
  let data: UnsavedProfileData
  private let folder: TemporaryFolder
  private let defaultsName: String

  init(continuing earlier: Fixture? = nil) throws {
    folder = try earlier?.folder ?? TemporaryFolder()
    defaultsName = earlier?.defaultsName ?? "unsaved-profiles-\(UUID().uuidString)"
    let root = folder.url
    data = UnsavedProfileData(
      backend: engine, directory: { root.appending(path: $0.uuidString) },
      removeDirectory: { try await ProfileDataDirectoryRemoval.removeIfPresent(at: $0) },
      defaults: UserDefaults(suiteName: defaultsName), pause: .zero)
  }

  /// Leaves a cookie file, as a sign-in does.
  func signIn(_ id: UUID) throws -> URL {
    try folder.write("session", to: "\(id.uuidString)/Cookies")
    return folder.url.appending(path: id.uuidString)
  }

  func cleanUp() {
    folder.remove()
    UserDefaults.standard.removePersistentDomain(forName: defaultsName)
  }
}

@MainActor
private final class EngineStub: ProfileSettingsBackend {
  var refusals = 0
  private(set) var loaded: [UUID] = []
  private(set) var deleted: [UUID] = []

  func loadProfile(_ id: UUID) async throws { loaded.append(id) }
  func clearSiteData(_ id: UUID) async throws {}
  func clearCache(_ id: UUID) async throws {}
  func permissionOrigins(_ id: UUID) async throws -> [String] { [] }
  func permissions(_ id: UUID, origin: String) async throws -> [String: NSDictionary] { [:] }
  func resetPermissions(_ id: UUID, origin: String) async throws {}
  func thirdPartyCookiesBlocked(_ id: UUID) -> Bool? { false }
  func setThirdPartyCookiesBlocked(_ blocked: Bool, profileID: UUID) async throws {}
  func deleteProfile(_ id: UUID) async throws {
    guard refusals == 0 else {
      refusals -= 1
      throw CocoaError(.fileWriteNoPermission)
    }
    deleted.append(id)
  }
}
