// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppIntents
import AppKit
import BrowserCore
import ChromiumBridge
import Testing

@testable import ArcusisBrowser

@Suite(.serialized) @MainActor
struct ShaarAppIntentsTests {
  @Test func listAndQueryUseStableIdentifiersAndLiveProfileNames() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let store = fixture.store
    let first = store.session.spaces[0]
    let other = store.session.spaces[1]
    #expect(store.createSpace(name: first.name, sharingProfile: other.profileID, tint: .ocean))
    let duplicate = store.session.selectedSpace
    try fixture.host.newWindow()

    let query = ShaarSpaceEntity.defaultQuery
    let result = try await ShaarListSpacesIntent().perform()
    let spaces = try #require(result.value)
    #expect(spaces.map(\.id) == store.session.spaces.map(\.id))
    #expect(spaces.map(\.name) == [first.name, other.name, first.name])
    #expect(spaces[0].profileName != spaces[2].profileName)
    #expect(spaces[1].profileName == spaces[2].profileName)
    #expect(try await query.suggestedEntities().map(\.id) == spaces.map(\.id))
    #expect(store.updateSpace(duplicate.id, name: "Research", tint: .ocean))
    try fixture.host.workspace.renameProfile(other.profileID, name: "Projects")
    let found = try await query.entities(for: [duplicate.id, UUID(), first.id])
    #expect(found.map(\.id) == [duplicate.id, first.id])
    #expect(found.map(\.name) == ["Research", first.name])
    #expect(found.first?.profileName == "Projects")
    #expect(try await query.entities(for: []).isEmpty)
  }

  @Test func focusKeepsOrSelectsTheConfiguredSpaceAndProfile() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let store = fixture.store
    let before = store.session
    let focus = ShaarFocusFilterIntent()
    #expect(focus.space == nil)
    #expect(String(localized: focus.displayRepresentation.title) == "Keep Current Space")
    _ = try await focus.perform()
    #expect(store.session == before)

    let entity = try ShaarIntentRouter.spaces()[1]
    focus.space = entity
    #expect(String(localized: focus.displayRepresentation.title) == entity.name)
    #expect(
      String(localized: try #require(focus.displayRepresentation.subtitle)) == entity.profileName)
    _ = try await focus.perform()
    #expect(store.session.selectedSpaceID == entity.id)
    #expect(store.session.selectedSpace.profileID == before.spaces[1].profileID)

    _ = try await ShaarFocusFilterIntent().perform()
    #expect(store.session.selectedSpaceID == entity.id)
    #expect(fixture.host.contexts.count == 1)
  }

  @Test func launchAppliesAnActiveFocusUnlessANewerIntentArrives() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let first = fixture.store.session.selectedSpaceID
    let other = fixture.store.session.spaces[1].id
    await ShaarIntentRouter.start(in: fixture.host) { other }.value
    #expect(fixture.store.session.selectedSpaceID == other)
    let pending = ShaarIntentRouter.start(in: fixture.host) { first }
    try ShaarIntentRouter.applyFocus(nil)
    await pending.value
    #expect(fixture.store.session.selectedSpaceID == other)
    let lookup = ShaarIntentRouter.start(in: fixture.host) { other }
    try ShaarIntentRouter.select(first)
    await lookup.value
    #expect(fixture.store.session.selectedSpaceID == first)
  }

  @Test func aSheetPreventsChangingTheSpaceUnderTheUser() throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let before = fixture.store.session
    fixture.store.sheet = .downloads(profileID: before.selectedSpace.profileID)
    #expect(throws: ShaarIntentError.unavailable) {
      try ShaarIntentRouter.select(before.spaces[1].id)
    }
    #expect(fixture.store.session == before)
  }

  @Test func shortcutsTargetOnlyTheFocusedOrdinaryWindow() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let first = fixture.store.session
    let window = try fixture.host.newWindow()
    try fixture.host.workspace.focusWindow(window)
    let second = try #require(fixture.host.contexts[window]).store
    let spaces = try ShaarIntentRouter.spaces()
    let open = ShaarOpenURLIntent()
    open.space = spaces[1]
    open.url = try #require(URL(string: "https://example.org/research?q=swift"))
    _ = try await open.perform()
    #expect(second.session.selectedSpaceID == spaces[1].id)
    #expect(second.session.selectedPage?.tab.url == open.url)
    let change = ShaarSwitchSpaceIntent()
    change.space = spaces[0]
    _ = try await change.perform()
    #expect(second.session.selectedSpaceID == spaces[0].id)
    #expect(second.session.spaces[1].tabs.map(\.url) == [open.url])
    #expect(fixture.store.session == first)
  }

  @Test func removedSpaceCannotBeReplacedByOneWithTheSameName() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let stale = try ShaarIntentRouter.spaces()[1]
    #expect(fixture.store.removeSpace(stale.id))
    #expect(fixture.store.createSpace(name: stale.name, sharingProfile: nil, tint: .ocean))
    let before = fixture.store.session
    #expect(try await ShaarSpaceQuery().entities(for: [stale.id]).isEmpty)
    let change = ShaarSwitchSpaceIntent()
    change.space = stale
    await #expect(throws: ShaarIntentError.missingSpace) { try await change.perform() }
    let focus = ShaarFocusFilterIntent()
    focus.space = stale
    await #expect(throws: ShaarIntentError.missingSpace) { try await focus.perform() }
    #expect(fixture.store.session == before)
  }

  @Test func invalidLinksCannotSwitchSpacesOrOpenTabs() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let before = fixture.store.session
    let open = ShaarOpenURLIntent()
    open.space = try ShaarIntentRouter.spaces()[1]
    for address in [
      "file:///tmp/local", "javascript:alert(1)", "https://user:password@example.org",
      "https://example.org:99999/", "https://example.org/" + String(repeating: "a", count: 32768),
    ] {
      open.url = try #require(URL(string: address))
      await #expect(throws: ShaarIntentError.invalidURL) { try await open.perform() }
      #expect(fixture.store.session == before)
    }
  }

  @Test func focusDoesNotCreateAWindowButExplicitShortcutsCan() async throws {
    let fixture = try Fixture()
    defer { fixture.close() }
    let target = try ShaarIntentRouter.spaces()[1]
    let context = try #require(fixture.host.contexts.values.first)
    context.engine.onClosed?(false)
    #expect(fixture.host.contexts.isEmpty)
    try ShaarIntentRouter.applyFocus(target.id)
    #expect(fixture.host.contexts.isEmpty)
    let change = ShaarSwitchSpaceIntent()
    change.space = target
    _ = try await change.perform()
    let created = try #require(fixture.host.contexts.values.first)
    #expect(!created.store.isPrivate)
    #expect(created.store.session.selectedSpaceID == target.id)
  }

  @Test func unavailableBrowserFailsWithoutReturningStaleData() async throws {
    await #expect(throws: ShaarIntentError.unavailable) {
      try await ShaarSpaceQuery().allEntities()
    }
    _ = try await ShaarFocusFilterIntent().perform()
    for error in [ShaarIntentError.invalidURL, .missingSpace, .unavailable] {
      #expect(error.errorDescription?.isEmpty == false)
    }
    #expect(ShaarAppShortcuts.appShortcuts.count == 3)
  }

  #if !SHAAR_APPSTORE
    @Test func privateWindowCannotSupplyEntitiesOrReceiveActionsEvenWhenKey() async throws {
      let runtime = AgentTabsRuntime()
      let host = NativeBrowserHost(
        events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
        presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { runtime.keyWindow })
      defer {
        ShaarIntentRouter.stop()
        host.detach()
        for window in runtime.windows.values { window.close() }
      }
      try host.restore()
      ShaarIntentRouter.start(in: host) { nil }
      let ordinary = try #require(host.contexts.values.first).store
      let expected = try ShaarIntentRouter.spaces()
      host.perform(.newPrivateWindow)
      let owner = try #require(host.privateWindowOwners.first)
      runtime.keyWindow = owner.window
      owner.store.perform(.open(try #require(URL(string: "https://private.example/secret"))))
      let snapshot = owner.store.session
      #expect(snapshot.selectedSpace.profileID == ordinary.session.selectedSpace.profileID)
      let query = ShaarSpaceQuery()
      #expect(try await query.allEntities().map(\.id) == expected.map(\.id))
      #expect(try await query.entities(for: snapshot.spaces.map(\.id)).isEmpty)
      #expect(throws: ShaarIntentError.missingSpace) {
        try ShaarIntentRouter.select(snapshot.selectedSpaceID)
      }
      try ShaarIntentRouter.applyFocus(expected[1].id)
      #expect(ordinary.session.selectedSpaceID == expected[1].id)
      let open = ShaarOpenURLIntent()
      open.url = try #require(URL(string: "https://public.example/"))
      open.space = expected[0]
      _ = try await open.perform()
      #expect(ordinary.session.selectedPage?.tab.url == open.url)
      #expect(owner.store.session == snapshot)
      runtime.quits = true
      #expect(throws: ShaarIntentError.unavailable) { try ShaarIntentRouter.spaces() }
    }
  #endif
}

@MainActor
private final class Fixture {
  let runtime = PageWindowRuntime()
  let host: NativeBrowserHost
  let store: BrowserStore

  init() throws {
    host = NativeBrowserHost(
      events: BrowserRuntimeEvents(runtime: runtime), workspace: try BrowserWorkspaceStore(),
      presentation: .hiddenProbe, usesPrimaryWindow: false, keyWindow: { nil })
    try host.restore()
    store = try #require(host.contexts.values.first).store
    ShaarIntentRouter.start(in: host) { nil }
  }

  func close() {
    ShaarIntentRouter.stop()
    host.detach()
    for window in runtime.created { window.close() }
  }
}
