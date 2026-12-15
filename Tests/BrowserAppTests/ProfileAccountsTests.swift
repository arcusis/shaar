// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

struct ProfileAccountsTests {
  @Test func blankAccountNameUsesEmailForBadgeInitials() {
    let account = ConnectedAccount(
      provider: .google, email: "alex@example.test", name: " \t\n")
    #expect(account.initials == "A")
  }

  @Test func googleAccountListReadsThePrimarySignedInAccount() {
    let body = """
      ["gaia.l.a.r",[["gaia.l.a",1,"Alex Example","alex@example.com","https://lh3.googleusercontent.com/a/photo",1,1,0,null,1,"1234"],["gaia.l.a",1,"Second","second@example.com","",1,1,0,null,1,"5678"]]]
      """
    let account = GoogleAccountList.accounts(fromBody: body)?.first
    #expect(account?.email == "alex@example.com")
    #expect(account?.name == "Alex Example")
    #expect(account?.photoURL?.host() == "lh3.googleusercontent.com")
    #expect(GoogleAccountList.accounts(fromBody: #"["gaia.l.a.r",[]]"#) == [])
    #expect(GoogleAccountList.accounts(fromBody: "") == nil)
    #expect(GoogleAccountList.readScript.contains("open('POST', location.href"))
    #expect(GoogleAccountList.accounts(fromBody: "<html>Sign in</html>") == nil)
  }

  @Test func googleAccountListRejectsOversizedResponseBodies() throws {
    let body = try JSONSerialization.data(withJSONObject: [
      "gaia.l.a.r",
      [["gaia.l.a", 1, "Alex Example", "alex@example.com", "https://photos.example/avatar.png"]],
      String(repeating: "x", count: 1_048_576),
    ])
    let text = try #require(String(data: body, encoding: .utf8))
    #expect(text.utf8.count > 1_048_576)
    #expect(GoogleAccountList.accounts(fromBody: text) == nil)
  }

  @Test func googlePhotoURLRejectsInvalidAuthorities() {
    #expect(
      GoogleAccountList.photoURL(from: "https://user:secret@photos.example/avatar.png") == nil)
    #expect(GoogleAccountList.photoURL(from: "https://user@photos.example/avatar.png") == nil)
    #expect(GoogleAccountList.photoURL(from: "https://photos.example:65536/avatar.png") == nil)
    #expect(GoogleAccountList.photoURL(from: "https://photos.example/user@avatar.png") != nil)
  }

  @Test func providersRecognizeTheirSignedInLandingPages() {
    #expect(AccountProvider.google.isSignedInPage(URL(string: "https://myaccount.google.com/")!))
    #expect(AccountProvider.google.isSignedInPage(URL(string: "https://www.google.com/")!))
    #expect(AccountProvider.google.isSignedInPage(URL(string: "https://google.com/")!))
    #expect(AccountProvider.google.isSignedInPage(URL(string: "https://mail.google.com/mail/")!))
    #expect(
      !AccountProvider.google.isSignedInPage(URL(string: "https://accounts.google.com/v3/signin")!))
    #expect(!AccountProvider.google.isSignedInPage(URL(string: "https://google.com.evil.test/")!))
    #expect(
      AccountProvider.microsoft.isSignedInPage(URL(string: "https://www.microsoft365.com/?auth=2")!)
    )
    #expect(
      !AccountProvider.microsoft.isSignedInPage(URL(string: "https://www.microsoft365.com/login")!))
    #expect(
      MicrosoftSignInPage.isSignInPage(URL(string: "https://login.microsoftonline.com/common")!))
    #expect(AccountProvider.allCases.allSatisfy { $0.logo != nil })
  }

  @Test func signedInAccountEvidenceRejectsCredentialedAndNonstandardAuthorities() {
    let urls: [(AccountProvider, String)] = [
      (.google, "www.google.com"), (.microsoft, "www.microsoft365.com"),
      (.apple, "www.icloud.com"),
    ]
    for (provider, host) in urls {
      #expect(!provider.isSignedInPage(URL(string: "https://user:secret@\(host)/")!))
      #expect(!provider.isSignedInPage(URL(string: "https://\(host):8443/")!))
      #expect(provider.isSignedInPage(URL(string: "https://\(host):443/")!))
    }
  }

  @Test func microsoftWorkAccountRedirectsCaptureEmailFromExternalIdentityProvider() {
    let microsoft = URL(
      string: "https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize")!
    let okta = URL(string: "https://acme.okta.com/login/login.htm?login_hint=worker%40acme.test")!
    let adfs = URL(string: "https://sso.acme.test/adfs/ls/?username=worker%40acme.test")!
    let ping = URL(string: "https://id.acme.test/as/authorization.oauth2?email=worker%40acme.test")!

    #expect(MicrosoftSignInPage.isSignInPage(microsoft))
    #expect(MicrosoftSignInPage.isIdentityProviderPage(okta))
    #expect(MicrosoftSignInPage.isIdentityProviderPage(adfs))
    #expect(MicrosoftSignInPage.isIdentityProviderPage(ping))
    #expect(MicrosoftSignInPage.email(in: okta) == "worker@acme.test")
    #expect(MicrosoftSignInPage.email(in: adfs) == "worker@acme.test")
    #expect(MicrosoftSignInPage.email(in: ping) == "worker@acme.test")
    #expect(
      MicrosoftSignInPage.email(in: okta, pageText: "worker@acme.test") == "worker@acme.test")
    #expect(MicrosoftSignInPage.email(in: okta, pageText: "Continue") == "worker@acme.test")
  }

  @Test func microsoftSignInReadsEmailOnItsOwnPagesAndOnCompanyIdentityProviders() {
    let pages = [
      "https://login.live.com/oauth20_authorize.srf",
      "https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
      "https://acme.okta.com/app/office365/sso/wsfed/passive",
      "https://sts.acme.test/adfs/ls/",
      "https://sso.connect.pingidentity.com/sso/as/authorization.oauth2",
    ]
    for page in pages {
      #expect(MicrosoftSignInPage.mayShowAccountEmail(URL(string: page)!), "\(page)")
    }
    let notIdentityProviders = [
      "https://m365.cloud.microsoft/login", "https://www.microsoft365.com/login",
      "https://account.live.com/", "https://www.office.com/", "http://sso.acme.test/adfs/ls/",
    ]
    for page in notIdentityProviders {
      #expect(!MicrosoftSignInPage.isIdentityProviderPage(URL(string: page)!), "\(page)")
    }
    let signIn = URL(string: "https://login.microsoftonline.com/common/login")!
    #expect(
      MicrosoftSignInPage.email(in: signIn, pageText: "  person@outlook.com\n")
        == "person@outlook.com")
    #expect(MicrosoftSignInPage.email(in: signIn, pageText: "Sign in") == nil)
    #expect(MicrosoftSignInPage.email(in: signIn, pageText: "a@b@c.test") == nil)
    #expect(MicrosoftSignInPage.emailScript.contains("#mectrl_currentAccount_secondary"))
    #expect(MicrosoftSignInPage.emailScript.contains("#userNameInput"))
  }

  @Test @MainActor func aProfileKeepsOneAccountPerProviderInConnectionOrder() {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let file = root.appending(path: "preferences.json")
    defer { try? FileManager.default.removeItem(at: root) }
    let profile = UUID()
    let store = BrowserPreferencesStore(fileURL: file)
    store.setAccount(ConnectedAccount(provider: .google, email: "old@example.com"), for: profile)
    store.setAccount(ConnectedAccount(provider: .google, email: "new@example.com"), for: profile)
    #expect(store.accounts(for: profile).map(\.email) == ["new@example.com"])
    store.setAccount(
      ConnectedAccount(provider: .microsoft, email: "work@example.com"), for: profile)
    store.setAccount(
      ConnectedAccount(provider: .google, email: "work@example.com"), for: profile)

    let reloaded = BrowserPreferencesStore(fileURL: file)
    #expect(reloaded.accounts(for: profile).map(\.provider) == [.google, .microsoft])
    #expect(
      reloaded.accounts(for: profile).map(\.email) == ["work@example.com", "work@example.com"])
    #expect(reloaded.accounts(for: UUID()).isEmpty)
    reloaded.removeAccount(.microsoft, for: profile)
    #expect(reloaded.accounts(for: profile).map(\.provider) == [.google])
    reloaded.removeAccount(.google, for: profile)
    #expect(reloaded.accounts(for: profile).isEmpty)
  }

  @Test func identityAccountIsTheFirstConnectedAccount() {
    let google = ConnectedAccount(provider: .google, email: "alex@example.com")
    let microsoft = ConnectedAccount(provider: .microsoft, email: "alex@example.org")
    #expect([ConnectedAccount]().identityAccount == nil)
    #expect([microsoft, google].identityAccount == microsoft)
    #expect([google, microsoft].identityAccount == google)
  }

  @Test @MainActor func identityAccountSurvivesConnectingMoreProviders() {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let profile = UUID()
    let store = BrowserPreferencesStore(fileURL: file)
    store.setAccount(
      ConnectedAccount(provider: .microsoft, email: "first@example.com"), for: profile)
    store.setAccount(ConnectedAccount(provider: .google, email: "second@example.com"), for: profile)
    #expect(store.accounts(for: profile).identityAccount?.email == "first@example.com")
    store.setAccount(
      ConnectedAccount(provider: .microsoft, email: "renewed@example.com"), for: profile)
    #expect(store.accounts(for: profile).map(\.provider) == [.microsoft, .google])
    #expect(store.accounts(for: profile).identityAccount?.email == "renewed@example.com")
    store.removeAccount(.microsoft, for: profile)
    #expect(store.accounts(for: profile).identityAccount?.email == "second@example.com")
  }

  @Test func signInOptionsOfferOnlyProvidersNotYetConnected() {
    let google = ConnectedAccount(provider: .google, email: "alex@example.com")
    #expect(AccountSignInOption.connectable(alongside: []) == AccountSignInOption.allCases)
    #expect(
      AccountSignInOption.connectable(alongside: [google]) == [
        .microsoftPersonal, .microsoftWork, .apple,
      ])
  }

  @Test func connectButtonsShowOnlyRemainingProvidersPerProfile() {
    let google = ConnectedAccount(provider: .google, email: "alex@example.com")
    let microsoft = ConnectedAccount(provider: .microsoft, email: "alex@example.com")
    let apple = ConnectedAccount(provider: .apple, email: "alex@example.com")
    #expect(AccountProvider.connectable(alongside: []) == [.google, .microsoft, .apple])
    #expect(AccountProvider.connectable(alongside: [google]) == [.microsoft, .apple])
    #expect(AccountProvider.connectable(alongside: [google, microsoft]) == [.apple])
    #expect(AccountProvider.connectable(alongside: [google, microsoft, apple]).isEmpty)
  }
}

extension ProfileAccountsTests {
  @Test @MainActor func profileAccountPreferencesPersistAcrossReload() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let file = root.appending(path: "preferences.json")
    defer { try? FileManager.default.removeItem(at: root) }
    let profile = UUID()
    let account = ConnectedAccount(provider: .google, email: "member@example.test")
    let store = BrowserPreferencesStore(fileURL: file)
    store.setAccount(account, for: profile)

    let reloaded = BrowserPreferencesStore(fileURL: file)
    #expect(reloaded.accounts(for: profile) == [account])
  }
}
