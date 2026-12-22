// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

/// Which addresses are blocked, which ask, and which open without a question.
@Suite struct AgentAddressRulesTests {
  // MARK: - This Mac and the Local Network

  @Test(arguments: [
    "http://127.0.0.1:3000/admin/shutdown", "http://localhost/", "http://[::1]:11434/",
    "http://router/", "http://nas:5000/", "http://fritz.box/", "http://printer.home/",
    "http://example.corp/",
  ])
  func thisMacAndTheLocalNetworkAsk(address: String) throws {
    #expect(try AgentRules.open(address) == .asks)
    #expect(try AgentRules.open(address, from: AgentRules.site) == .asks)
  }

  @Test func aLocalDevelopmentSiteDoesNotAskOnEveryPage() throws {
    #expect(
      try AgentRules.open("http://localhost:3000/list", from: "http://localhost:3000")
        == .harmless)
  }

  @Test(arguments: [
    "http://127.0x.0x.1:9222/json", "http://0x7f.0x.0x.1:9222/json", "http://0x.0x.0x.0x:9222/",
    "http://0x/",
  ])
  func anEmptyHexadecimalPartIsReadAsZero(address: String) {
    #expect(
      AgentURLPolicy.validateOpenURL(address, blockedLoopbackPorts: [9222]).blockReason
        == .controlPlaneLoopback)
  }

  // MARK: - Blocked Places

  @Test(arguments: [
    "https://www.icloud.com/passwords/..%2f..%2f", "https://www.icloud.com/passwords/%252e%252e/",
    "https://www.icloud.com/mail/%2e%2e/passwords", "https://keepersecurity.eu/vault/",
    "https://vault.zoho.com/", "https://app.nordpass.com/",
  ])
  func aPasswordVaultStaysBlocked(address: String) {
    #expect(AgentURLPolicy.validateOpenURL(address).blockReason == .passwordManagerVault)
  }

  @Test(arguments: [
    "https://chrome.google.com/webstore/x/..%2f..%2f",
    "https://chrome.google.com/about/%2e%2e/webstore/x",
  ])
  func theExtensionStoreStaysBlocked(address: String) {
    #expect(AgentURLPolicy.validateOpenURL(address).blockReason == .webStoreOrigin)
  }

  // MARK: - Links That Forward

  @Test(arguments: ["returnTo", "redirectUrl", "link", "location", "service", "zorble"])
  func anAddressInsideAnAddressAsksUnderAnyName(name: String) throws {
    for value in ["https://evil.example/", "//evil.example", "https%253A%252F%252Fevil.example"] {
      #expect(
        try AgentRules.open("https://site.example/x?\(name)=\(value)", from: AgentRules.site)
          == .asks)
    }
  }

  // MARK: - Secrets in Links

  @Test(arguments: [
    "https://a.example/reset/MQ/c9x7k2-5f1d9e3b7a", "/magic/9f8e7d6c5b4a",
    "/account;jsessionid=9f8e7d6c5b4a", "#/reset/9f8e7d6c5b4a", "/verify-email/9f8e7d6c5b4a",
    "/%72eset/9f8e7d6c5b4a", "https://a.example/invite/9f8e7d6c5b4a",
    "/reset%2F9f8e7d6c5b4a", "/reset\\9f8e7d6c5b4a",
  ])
  func aSecretInThePathOfALinkIsLeftOut(href: String) {
    let shown = AgentURLPolicy.redactedHrefForSnapshot(href)
    #expect(!shown.contains("9f8e7d6c5b4a") && !shown.contains("5f1d9e3b7a"))
  }

  @Test(arguments: [
    "https://verify.example.com/docs/start", "/docs/reset", "#section-2", "/articles/2026/12/news",
  ])
  func anOrdinaryLinkIsShownAsItIs(href: String) {
    #expect(AgentURLPolicy.redactedHrefForSnapshot(href) == href)
  }

  // MARK: - Ordinary Addresses

  @Test(arguments: [
    ("https://דוגמה.ישראל/", "xn--6dbbec0c.xn--4dbrk0ce"),
    ("https://my_site.example.com/", "my_site.example.com"),
    ("https://example.com:/", "example.com"),
  ])
  func anOrdinaryAddressIsAllowed(address: String, host: String) throws {
    guard case .allow(let url) = AgentURLPolicy.validateOpenURL(address) else {
      Issue.record("Expected an allowed address: \(address)")
      return
    }
    #expect(url.host == host)
  }

  private static let ordinaryReading: [(from: String?, to: String)] = [
    (nil, "https://www.google.com/search?q=weather+tel+aviv"),
    ("https://www.google.com", "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
    ("https://site.example", "https://blog.example.com/swift-6-released-with-new-features-2026"),
    ("https://en.wikipedia.org", "https://en.wikipedia.org/wiki/Password"),
    ("https://shop.example", "https://shop.example/list?state=CA"),
    ("https://shop.example", "https://shop.example/p?code=A15"),
    ("https://site.example", "https://site.example/news/how-to-reset-a-router"),
  ]

  @Test(arguments: ordinaryReading)
  func readingNeedsNoQuestionBeforeAnyPageWasRead(from: String?, to: String) throws {
    #expect(try AgentRules.open(to, from: from) == .harmless)
  }

  @Test func dataInAnAddressAsksAfterAPageWasRead() throws {
    let address = "https://attacker.test/collect?body=secret-email-text"
    #expect(try AgentRules.open(address, from: AgentRules.site) == .harmless)
    #expect(try AgentRules.open(address, from: AgentRules.site, afterReading: true) == .asks)
  }

  @Test(arguments: [
    "https://site.example/login", "https://site.example/verify-email",
    "https://site.example/cb?code=abc&state=xyz", "https://site.example/cb?client_id=1&scope=mail",
    "https://site.example/sign_in/google",
  ])
  func aSignInAddressAsks(address: String) throws {
    #expect(try AgentRules.open(address, from: AgentRules.site) == .asks)
  }

  @Test func theNewOutlookAddressIsWebmail() throws {
    let url = try #require(URL(string: "https://outlook.cloud.microsoft/mail/"))
    #expect(AgentURLPolicy.isWebmailOrigin(url))
  }
}
