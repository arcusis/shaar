// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct MiniLinkRouterTests {
  private func makeSession() throws -> (
    session: BrowserSession, personalProfile: BrowserProfile, workProfile: BrowserProfile,
    personalSpace: BrowserSpace, workSpace: BrowserSpace
  ) {
    let personalProfile = BrowserProfile(name: "Personal", tint: .lavender)
    let workProfile = BrowserProfile(name: "Arcusis", tint: .forest)
    let personalSpace = BrowserSpace(
      profileID: personalProfile.id, name: "Personal", symbol: "house", tint: .lavender,
      tabs: [BrowserTab(url: URL(string: "https://youtube.com/watch?v=123")!)])
    let workSpace = BrowserSpace(
      profileID: workProfile.id, name: "Arcusis", symbol: "cloud", tint: .forest,
      tabs: [BrowserTab(url: URL(string: "https://app.clickup.com/t/123")!)])
    var session = try BrowserSession(
      profiles: [personalProfile, workProfile],
      spaces: [personalSpace, workSpace],
      selectedSpaceID: personalSpace.id)
    _ = session.addFavorite(
      profileID: workProfile.id,
      originalURL: URL(string: "https://dash.cloudflare.com/")!,
      title: "Cloudflare")
    return (session, personalProfile, workProfile, personalSpace, workSpace)
  }

  @Test func routesByExactAccountEmailLoginHint() throws {
    let fixture = try makeSession()
    let accounts: [UUID: [ConnectedAccount]] = [
      fixture.personalProfile.id: [ConnectedAccount(provider: .google, email: "alex@gmail.com")],
      fixture.workProfile.id: [ConnectedAccount(provider: .google, email: "alex@arcusis.com")],
    ]
    let url = URL(
      string:
        "https://accounts.google.com/o/oauth2/v2/auth?client_id=cli&redirect_uri=http://127.0.0.1:8765/cb&login_hint=alex%40arcusis.com"
    )!
    let destination = MiniLinkRouter.resolveDestination(
      for: url, session: fixture.session, accountsByProfile: accounts)
    #expect(destination == fixture.workSpace.id)
  }

  @Test func routesByGoogleHostedDomainAndMicrosoftTenantHint() throws {
    let fixture = try makeSession()
    let accounts: [UUID: [ConnectedAccount]] = [
      fixture.personalProfile.id: [ConnectedAccount(provider: .google, email: "alex@gmail.com")],
      fixture.workProfile.id: [ConnectedAccount(provider: .microsoft, email: "alex@arcusis.com")],
    ]
    let googleHD = URL(
      string: "https://accounts.google.com/o/oauth2/v2/auth?client_id=mcp&hd=arcusis.com")!
    #expect(
      MiniLinkRouter.resolveDestination(
        for: googleHD, session: fixture.session, accountsByProfile: accounts)
        == fixture.workSpace.id)

    let msTenant = URL(
      string: "https://login.microsoftonline.com/arcusis.com/oauth2/v2.0/authorize?client_id=cli")!
    #expect(
      MiniLinkRouter.resolveDestination(
        for: msTenant, session: fixture.session, accountsByProfile: accounts)
        == fixture.workSpace.id)
  }

  @Test func routesByUniqueSiteOwnershipForDirectAndEmbeddedOAuthURLs() throws {
    let fixture = try makeSession()
    // Direct URL matching an open tab in Arcusis space.
    let clickup = URL(string: "https://app.clickup.com/t/999")!
    #expect(
      MiniLinkRouter.resolveDestination(
        for: clickup, session: fixture.session, accountsByProfile: [:])
        == fixture.workSpace.id)

    // OAuth URL whose continue parameter points to a Favorite owned by Arcusis profile.
    let oauthContinue = URL(
      string:
        "https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fdash.cloudflare.com%2Flogin"
    )!
    #expect(
      MiniLinkRouter.resolveDestination(
        for: oauthContinue, session: fixture.session, accountsByProfile: [:])
        == fixture.workSpace.id)
  }

  @Test func genericAuthURLWithoutHintsFallsBackToLastActiveSpace() throws {
    let fixture = try makeSession()
    let genericGoogle = URL(
      string: "https://accounts.google.com/o/oauth2/v2/auth?redirect_uri=http://localhost:9999/cb")!
    #expect(
      MiniLinkRouter.resolveDestination(
        for: genericGoogle, session: fixture.session, accountsByProfile: [:]) == nil)
  }

  @Test func rememberedManualHostSwitchPersistsAndWinsOverSiteFallback() throws {
    let fixture = try makeSession()
    let url = URL(string: "https://mcp.linear.app/oauth/authorize?client_id=123")!
    let host = try #require(MiniLinkRouter.routingHost(for: url))
    #expect(host == "mcp.linear.app")

    let tempDir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let prefsURL = tempDir.appending(path: "preferences.json")

    let prefs = BrowserPreferencesStore(fileURL: prefsURL)
    prefs.setMiniLinkSpaceID(fixture.workSpace.id, forHost: host)

    prefs.flush()
    let reloaded = BrowserPreferencesStore(fileURL: prefsURL)
    let destination = MiniLinkRouter.resolveDestination(
      for: url, session: fixture.session, accountsByProfile: [:],
      rememberedHosts: reloaded.rememberedMiniLinkRoutes())
    #expect(destination == fixture.workSpace.id)
  }
}
