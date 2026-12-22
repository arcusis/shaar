// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import ShaarAgentProtocol
  import SwiftUI
  import Testing

  @testable import ArcusisBrowser

  @MainActor @Suite struct SettingsAIAgentsModelTests {
    private static let ourTool = AgentPeerKey.pairedGrant(
      grantID: AgentPeerVerifier.sharedCLIBucketID)

    private let home = UUID()
    private let other = AgentPeerKey.pairedGrant(grantID: UUID())
    private let vault = AgentTestVault()
    private let store: AgentControlStore
    private let model: SettingsAIAgentsModel

    init() {
      store = AgentControlStore(vault: vault, channel: .stable)
      model = SettingsAIAgentsModel(store: store)
      model.reload(profileIDs: [home])
    }

    private func approval(
      _ agent: AgentPeerKey, level: AgentPermissionLevel = .ask, name: String = "Notes",
      marks: [String] = [], trust: AgentTrustTier = .adHocOrUnsigned,
      lifetime: AgentApprovalLifetime = .untilQuit
    ) -> AgentApproval {
      AgentApproval(
        peerKey: agent, profileID: home, level: level, lifetime: lifetime, displayName: name,
        trustTier: trust, programDigests: marks)
    }

    private func stop(
      _ agent: AgentPeerKey, name: String = "Notes", marks: [String] = [],
      trust: AgentTrustTier = .adHocOrUnsigned
    ) -> AgentUserStop {
      AgentUserStop(
        peerKey: agent, profileID: home, displayName: name, trustTier: trust, programDigests: marks)
    }

    private func allow(_ approval: AgentApproval) throws {
      try store.turnOn(in: home)
      try store.allow(approval)
      model.refresh()
    }

    // MARK: - Profiles

    @Test func openingThePageTurnsNothingOn() {
      #expect(model.profilesTurnedOn.isEmpty)
      #expect(vault.data == nil)
      #expect(vault.writes == 0)
    }

    @Test func theSwitchChangesOnlyItsProfile() {
      let work = UUID()
      model.reload(profileIDs: [home, work])
      model.setOn(true, in: home)
      #expect(model.profilesTurnedOn == [home])
      model.setOn(false, in: home)
      #expect(model.profilesTurnedOn.isEmpty)
      #expect(!store.isOn(in: home))
    }

    @Test func aYesThatCannotBeSavedIsShownAsNo() {
      vault.fail(writing: .refused(code: 5))
      model.setOn(true, in: home)
      #expect(model.profilesTurnedOn.isEmpty)
      #expect(model.failureText != nil)
      vault.fail()
      model.setOn(true, in: home)
      #expect(model.profilesTurnedOn == [home])
      #expect(model.failureText == nil)
    }

    @Test func aNoThatCannotBeSavedCountsAndSaysSo() {
      model.setOn(true, in: home)
      vault.fail(writing: .refused(code: 5))
      model.setOn(false, in: home)
      #expect(model.profilesTurnedOn.isEmpty)
      #expect(model.unsavedChangesText != nil)
      #expect(model.failureText == nil)
    }

    /// Another program holds the lock. Nothing is wrong with what is saved, so the switches stay.
    @Test func aYesThatHasToWaitTooLongSaysWhy() throws {
      let folder = try AgentPrivateFolder(at: vault.folder)
      let lock = try folder.lock(AgentTestVault.lockName, patience: .zero)
      model.setOn(true, in: home)
      try lock.close()
      #expect(model.problem == nil)
      #expect(model.profilesTurnedOn.isEmpty)
      #expect(model.failureText?.contains(AgentTestVault.lockName) == true)
    }

    /// The user turns the profile off while turning it on still waits.
    @Test func aYesThatTheUserTookBackIsNoFailure() {
      let (store, home) = (store, home)
      let isSaved = DispatchSemaphore(value: 0)
      vault.beforeLock {
        Thread.detachNewThread {
          try? store.turnOff(in: home)
          isSaved.signal()
        }
        let end = ContinuousClock.now + .seconds(5)
        while !store.hasUnsavedChanges, ContinuousClock.now < end { usleep(1_000) }
      }
      model.setOn(true, in: home)
      isSaved.wait()
      #expect(model.failureText == nil)
      #expect(!store.isOn(in: home))
    }

    // MARK: - An entry that cannot be used

    @Test func aProblemIsShownAndEndsWithTryAgain() {
      model.setOn(true, in: home)
      vault.fail(reading: .locked)
      model.tryAgain()
      #expect(model.problem == .locked)
      #expect(model.profilesTurnedOn.isEmpty)
      vault.fail()
      model.tryAgain()
      #expect(model.problem == nil)
      #expect(model.profilesTurnedOn == [home])
    }

    @Test func onlyADamagedEntryCanBeReplaced() {
      #expect(AgentControlProblem.damaged.repair == .startAgain)
      for problem in [
        AgentControlProblem.locked, .refused(code: 5), .inTheWay("/a"), .cannotLock("/a"),
      ] {
        #expect(problem.repair == .tryAgain)
      }
      for problem in [AgentControlProblem.newer, .notAvailable] {
        #expect(problem.repair == nil)
      }
    }

    @Test func startingAgainAsksFirst() throws {
      let damaged = Data("no entry".utf8)
      vault.data = damaged
      model.tryAgain()
      #expect(model.problem == .damaged)

      model.askToStartAgain()
      model.closeStartAgainQuestion()
      #expect(model.startAgainQuestion == nil)
      #expect(vault.data == damaged)

      model.askToStartAgain()
      #expect(vault.data == damaged)
      model.startAgain(try #require(model.startAgainQuestion))
      #expect(model.problem == nil)
      #expect(model.startAgainQuestion == nil)
      #expect(model.profilesTurnedOn.isEmpty)
      #expect(vault.data != damaged)
    }

    // MARK: - Permissions

    @Test func onlyOurToolCanGetAlwaysAndNothingChoosesItForTheUser() throws {
      try allow(approval(Self.ourTool))
      let ours = try #require(model.permissions.first)
      #expect(model.lifetimes(for: ours) == [.untilQuit, .always])
      #expect(ours.lifetime == .untilQuit)
      #expect(model.lifetimes(for: approval(other)) == [.untilQuit])

      model.setLevel(.full, for: ours.key)
      #expect(model.permissions.first?.level == .full)
      #expect(model.permissions.first?.lifetime == .untilQuit)
      model.setLifetime(.always, for: ours.key)
      #expect(model.permissions.first?.lifetime == .always)
    }

    @Test func nothingIsAlwaysWhereOtherProgramsCanWrite() {
      let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: folder) }
      let model = SettingsAIAgentsModel(
        store: AgentControlStore(vault: AgentFileVault(folder: folder), channel: .stable))
      #expect(model.lifetimes(for: approval(Self.ourTool)) == [.untilQuit])
    }

    /// The page can show a permission that ended a moment ago.
    @Test func aPermissionThatEndedDoesNotComeBack() throws {
      let permission = approval(other)
      try allow(permission)
      try store.stop(stop(other))
      model.setLevel(.full, for: permission.key)
      #expect(model.permissions.isEmpty)
      #expect(store.approvalsOfStoppedAgents().map(\.level) == [.ask])

      try store.letBackIn(permission.key)
      try store.forget(permission.key)
      model.setLevel(.full, for: permission.key)
      #expect(store.approvals().isEmpty)
    }

    @Test func anEditDoesNotBringBackWhatAnotherCopyOfShaarRemoved() throws {
      let permission = approval(Self.ourTool, level: .full, lifetime: .always)
      try allow(permission)
      let otherCopy = AgentControlStore(vault: vault, channel: .stable)
      otherCopy.reload()
      try otherCopy.allow(approval(Self.ourTool, level: .read, lifetime: .always))
      model.setLifetime(.untilQuit, for: permission.key)
      #expect(model.permissions.map(\.level) == [.read])

      model.setLifetime(.always, for: permission.key)
      otherCopy.reload()
      try otherCopy.forget(permission.key)
      model.setLevel(.ask, for: permission.key)
      #expect(model.permissions.isEmpty)
      #expect(store.approvals().isEmpty)
    }

    @Test func removingTakesBackOneOrAll() throws {
      try allow(approval(other))
      try allow(approval(Self.ourTool))
      model.remove(approval(other).key)
      #expect(model.permissions.map(\.peerKey) == [Self.ourTool])
      model.removeAll()
      #expect(model.permissions.isEmpty)
      #expect(store.approvals().isEmpty)
    }

    // MARK: - Stopped agents

    @Test func stoppedAgentsAreAListOfTheirOwn() throws {
      try allow(approval(other, level: .full))
      try store.stop(stop(other))
      model.refresh()
      #expect(model.permissions.isEmpty)
      let agent = try #require(model.stoppedAgents.first)
      #expect(agent.permissions.map(\.level) == [.full])
      #expect(agent.notes.contains { $0.contains(AgentPermissionLevel.full.settingsTitle) })

      model.allowAgain(agent.key)
      #expect(model.stoppedAgents.isEmpty)
      #expect(model.permissions.map(\.level) == [.full])
    }

    /// A program gets a new key with every connection, so one stop can cover several permissions.
    @Test func allowingAgainNamesEverythingThatComesBack() throws {
      try allow(approval(other, level: .read, marks: ["m"]))
      try allow(approval(.pairedGrant(grantID: UUID()), level: .full, marks: ["m"]))
      try store.stop(stop(other, marks: ["m"]))
      model.refresh()
      let agent = try #require(model.stoppedAgents.first)
      let text = agent.notes.joined()
      model.allowAgain(agent.key)
      #expect(Set(model.permissions.map(\.level)) == [.read, .full])
      for level in [AgentPermissionLevel.read, .full] {
        #expect(text.contains(level.settingsTitle))
      }
      #expect(!text.contains(AgentPermissionLevel.ask.settingsTitle))
    }

    @Test func removingAllAlsoForgetsWhatAStoppedAgentWouldGetBack() throws {
      try allow(approval(other))
      try store.stop(stop(other))
      model.removeAll()
      #expect(model.stoppedAgents.count == 1)
      #expect(model.stoppedAgents.first?.permissions.isEmpty == true)
    }

    @Test func theLimitOfAStopIsSaidForUnprovenPrograms() {
      #expect(stop(other).limitText != nil)
      #expect(stop(Self.ourTool).limitText == nil)
      #expect(stop(other, trust: .verifiedTeamApp).limitText == nil)
    }

    /// Two programs were stopped. Now one of them lies in the place of the other.
    @Test func aProgramStoppedTwiceSaysWhyItStaysOut() throws {
      func program(place: String, code: String) -> VerifiedAgentPeer {
        VerifiedAgentPeer(
          peerKey: .pairedGrant(grantID: UUID()), trustTier: .adHocOrUnsigned,
          displayName: "Notes", cdHashHex: code, executablePath: place, pid: 1, pidVersion: 1)
      }
      for one in [program(place: "/a", code: "01"), program(place: "/b", code: "02")] {
        try store.stop(stop(one.peerKey, marks: one.programDigests))
      }
      model.refresh()
      #expect(model.stoppedAgents.map(\.isCoveredTwice) == [false, false])

      let moved = program(place: "/a", code: "02")
      #expect(store.isStopped(moved, profileID: home))
      model.refresh()
      #expect(model.stoppedAgents.map(\.isCoveredTwice) == [true, true])
      #expect(model.stoppedAgents.allSatisfy { $0.notes.count == 3 })

      model.allowAgain(model.stoppedAgents[0].key)
      #expect(store.isStopped(moved, profileID: home))
      #expect(model.stoppedAgents.map(\.isCoveredTwice) == [false])
    }

    // MARK: - Words

    /// Apple knows the developer. The name comes from the app, and nobody checked it.
    @Test func aSignatureIsNotCalledACheckedName() {
      let badge = approval(other, trust: .verifiedTeamApp).settingsBadge
      #expect(badge == SettingsL10n.string("Was signed by a developer known to Apple"))
      #expect(badge.contains("Apple"))
    }

    /// With "Always" an agent does not ask again, so the page must not promise that it does.
    @Test func thePageDoesNotPromiseThatAnAgentAlwaysAsks() {
      let text = SettingsAIAgentsPane.profilesFooter
      #expect(text.contains("needs your permission"))
      #expect(!text.contains("ask"))
    }

    /// A name that looks like the label of our tool and is far too long moves and cuts nothing.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func noNameCanPushTheLabelAway(direction: LayoutDirection) throws {
      func label(besides name: String) throws -> [UInt8] {
        try leadingPixels(
          of: SettingsAgentName(name: name, badge: "Unverified local tool")
            .frame(width: 180, alignment: .leading)
            .environment(\.layoutDirection, direction), width: 100, direction)
      }
      let short = try label(besides: "Notes")
      let long = "shaar command · Part of Shaar" + String(repeating: " ·", count: 200)
      #expect(looksTheSame(try label(besides: long), short))
      #expect(Set(short).count > 2)
    }

    // MARK: - Names

    @Test func anotherProgramCannotLookLikeOurTool() {
      let ours = approval(Self.ourTool, name: "Anything")
      let imitation = approval(other, name: ours.settingsName)
      #expect(ours.settingsName != "Anything")
      #expect(imitation.settingsBadge != ours.settingsBadge)
      // What is saved could claim any trust. Only the key says that it is our tool.
      #expect(approval(other, trust: .cliWrapper).settingsBadge == imitation.settingsBadge)
      #expect(approval(other, trust: .verifiedTeamApp).settingsBadge != ours.settingsBadge)
    }

    @Test func aNameCannotHideOrTurnText() {
      let name = approval(other, name: "No\u{202E}te\u{200B}s\n2").settingsName
      #expect(!name.unicodeScalars.contains("\u{202E}"))
      #expect(!name.contains("\n"))
      #expect(!approval(other, name: "\u{200B}").settingsName.isEmpty)
    }

    /// The first letter decides the direction of a line. The Latin name of the app would turn it.
    @Test(arguments: [
      "Shaar recognizes this app by its place and its code. If both change at once, it can ask you again.",
      "Shaar forgets which agents you stopped, so they can ask you again. AI control stays off until you turn it on for a profile.",
      "Shaar cannot recognize every button that sends or buys something. An agent with \"Ask before sensitive actions\" could press one without asking.",
    ])
    func aHebrewLineWithTheNameOfTheAppKeepsItsDirection(key: String) throws {
      let text = BrowserLocalization.string(key, table: "Settings", language: .hebrew)
      let first = try #require(text.unicodeScalars.first { $0.properties.isAlphabetic })
      #expect(text.contains("Shaar"))
      #expect(("\u{05D0}"..."\u{05EA}").contains(first))
    }

    // MARK: - Extensions

    @Test func extensionsThatReachFurtherAreNamed() {
      func item(enabled: Bool = true, hosts: [String] = [], access: String? = nil)
        -> ManagedExtension
      {
        ManagedExtension(
          id: "a", name: "A", version: "1", description: "", enabled: enabled, mayDisable: true,
          permissions: [], hostPermissions: hosts, siteAccess: access)
      }
      func warnings(_ item: ManagedExtension, isGlobal: Bool = false) -> Int {
        BrowserSettingsState.extensionWarnings(for: [item], isGlobal: { _ in isGlobal }).count
      }
      #expect(warnings(item(hosts: ["https://example.com/*"])) == 0)
      #expect(warnings(item(hosts: ["<all_urls>"])) == 1)
      #expect(warnings(item(hosts: ["<all_urls>"], access: "onClick")) == 0)
      #expect(warnings(item(access: "onAllSites"), isGlobal: true) == 2)
      #expect(warnings(item(enabled: false, access: "onAllSites"), isGlobal: true) == 0)
    }

    // MARK: - Deleting a profile

    @Test func deletingAProfileForgetsItsStops() async throws {
      try await withTwoProfiles { state, _, deleted, kept in
        try await state.deleteProfile(deleted, movingSpacesTo: kept)
        #expect(store.stops.map(\.profileID) == [kept])
        #expect(!store.isOn(in: deleted))
        #expect(store.isOn(in: kept))
      }
    }

    /// The saved settings are locked when the deletion begins, and can be read again during it.
    @Test func aProfileIsOffDuringItsDeletionAlsoIfTheSettingsWereLocked() throws {
      try store.turnOn(in: home)
      vault.fail(reading: .locked)
      model.tryAgain()
      model.turnOffBeforeDeletion(of: home)
      vault.fail()
      model.tryAgain()
      #expect(model.problem == nil)
      #expect(!store.isOn(in: home))
    }

    @Test func deletingAProfileThatWasNeverOnWritesNothing() {
      model.turnOffBeforeDeletion(of: UUID())
      #expect(vault.data == nil)
      #expect(vault.writes == 0)
      #expect(model.unsavedChangesText == nil)
    }

    /// It is off before any data goes. Its stops stay, because the profile stays.
    @Test func aDeletionThatFailsLeavesTheProfileOff() async throws {
      try await withTwoProfiles { state, backend, deleted, kept in
        backend.failureAction = "delete"
        await #expect(throws: CocoaError.self) {
          try await state.deleteProfile(deleted, movingSpacesTo: kept)
        }
        #expect(!store.isOn(in: deleted))
        #expect(store.isOn(in: kept))
        #expect(Set(store.stops.map(\.profileID)) == [deleted, kept])
      }
    }

    private func withTwoProfiles(
      _ body: (BrowserSettingsState, ProfileSettingsStub, UUID, UUID) async throws -> Void
    ) async throws {
      let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let workspace = try BrowserWorkspaceStore(
        file: WorkspaceFile(
          url: root.appending(path: "workspace.json"),
          legacySessionURL: root.appending(path: "legacy.json")))
      let ids = workspace.workspace.catalog.profiles.map(\.id)
      for id in ids.prefix(2) {
        try store.turnOn(in: id)
        try store.stop(
          AgentUserStop(
            peerKey: other, profileID: id, displayName: "Notes", trustTier: .adHocOrUnsigned))
      }
      let backend = ProfileSettingsStub()
      let state = BrowserSettingsState(
        workspace: workspace, preferences: BrowserPreferencesStore(), profileBackend: backend)
      state.aiAgents = model
      try await body(state, backend, ids[0], ids[1])
    }
  }

  /// Drawing the same twice can differ by one step of brightness. A letter that moved or is missing
  /// differs by far more.
  func looksTheSame(_ first: [UInt8], _ second: [UInt8]) -> Bool {
    first.count == second.count && zip(first, second).allSatisfy { abs(Int($0) - Int($1)) <= 8 }
  }

  /// The pixels of the first points of a view in the direction of reading.
  @MainActor
  func leadingPixels(
    of view: some View, width: Int, _ direction: LayoutDirection
  ) throws -> [UInt8] {
    let image = try #require(ImageRenderer(content: view).cgImage)
    let x = direction == .leftToRight ? 0 : image.width - width
    let part = try #require(
      image.cropping(to: CGRect(x: x, y: 0, width: width, height: image.height)))
    var pixels = [UInt8](repeating: 0, count: width * image.height * 4)
    let context = try #require(
      CGContext(
        data: &pixels, width: width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: image.height))
    return pixels
  }
#endif
