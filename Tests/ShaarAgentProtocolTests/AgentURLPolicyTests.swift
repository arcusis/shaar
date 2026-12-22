// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import ShaarAgentProtocol
import Testing

@Suite("AgentURLPolicy")
struct AgentURLPolicyTests {
  @Test func allowsValidHTTPAndHTTPSURLs() {
    let validURLs = [
      "https://example.com",
      "https://example.com/path?q=1#frag",
      "http://example.org:8080/api/v1",
      "HTTPS://Docs.Example.Com/guide",
      "http://127.0.0.1:3000/local-dev",
      "http://[::1]:4000/",
      "https://xn--bcher-kva.example/",
    ]
    for raw in validURLs {
      let decision = AgentURLPolicy.validateOpenURL(raw)
      #expect(decision.isAllowed, "Expected allowed URL: \(raw)")
      #expect(AgentURLPolicy.validateTabURL(raw).isAllowed)
    }
  }

  @Test func aboutBlankRequiresExplicitOptIn() {
    #expect(AgentURLPolicy.validateTabURL("about:blank").blockReason == .blockedScheme)
    #expect(AgentURLPolicy.validateOpenURL("about:blank").blockReason == .blockedScheme)
    #expect(AgentURLPolicy.validateTabURL("about:blank", allowAboutBlank: true).isAllowed)
    #expect(AgentURLPolicy.validateOpenURL("about:blank", allowAboutBlank: true).isAllowed)
    #expect(
      AgentURLPolicy.validateOpenURL("about:srcdoc", allowAboutBlank: true).blockReason
        == .blockedScheme
    )
    #expect(
      AgentURLPolicy.validateOpenURL("about:blank?x=1", allowAboutBlank: true).blockReason
        == .blockedScheme
    )
  }

  @Test func blocksAllExplicitlyDisallowedAndCustomSchemes() {
    let blockedURLs: [(String, String)] = [
      ("chrome://settings", "chrome"),
      ("chrome-untrusted://media-app", "chrome-untrusted"),
      ("chrome-search://local-ntp", "chrome-search"),
      ("chrome-distiller://reader", "chrome-distiller"),
      ("chrome-native://bookmarks", "chrome-native"),
      ("chrome-error://chromewebdata/", "chrome-error"),
      ("chrome-extension://abcdefghijklmnopabcdefghijklmnop/popup.html", "chrome-extension"),
      ("extension://abc/page.html", "extension"),
      ("devtools://devtools/bundled/inspector.html", "devtools"),
      ("view-source:https://example.com", "view-source"),
      ("file:///etc/passwd", "file"),
      ("filesystem:https://example.com/temporary/a.txt", "filesystem"),
      ("javascript:alert(1)", "javascript"),
      ("data:text/html,<h1>hi</h1>", "data"),
      ("vbscript:msgbox(1)", "vbscript"),
      ("blob:https://example.com/550e8400-e29b-41d4-a716-446655440000", "blob"),
      ("ftp://files.example.com/archive.tar.gz", "ftp"),
      ("ws://example.com/socket", "ws"),
      ("wss://example.com/socket", "wss"),
      ("about:preferences", "about"),
      ("mailto:user@example.com", "mailto"),
      ("tel:+15550100", "tel"),
      ("webcal://calendar.example.com/feed.ics", "webcal"),
      ("shaar://settings", "shaar"),
      ("shortcuts://run-shortcut?name=test", "shortcuts"),
      ("ssh://host.example.com", "ssh"),
      ("vnc://host.example.com", "vnc"),
      ("slack://open", "slack"),
      ("x-apple.systempreferences:com.apple.preference.security", "x-apple.systempreferences"),
    ]

    for (raw, expectedScheme) in blockedURLs {
      let decision = AgentURLPolicy.validateOpenURL(raw)
      guard case .block(let reason, let scheme, _) = decision else {
        Issue.record("Expected blocked URL: \(raw)")
        continue
      }
      #expect(reason == .blockedScheme, "Unexpected reason for \(raw): \(reason)")
      #expect(scheme == expectedScheme)
      #expect(AgentURLPolicy.redactedHrefForSnapshot(raw) == "[blocked-scheme:\(expectedScheme)]")
    }
  }

  @Test func blocksWhitespaceControlZeroWidthBiDiFormatVariationAndTagSmuggling() {
    #expect(
      AgentURLPolicy.validateOpenURL(" https://example.com").blockReason
        == .leadingOrTrailingWhitespace
    )
    #expect(
      AgentURLPolicy.validateOpenURL("https://example.com ").blockReason
        == .leadingOrTrailingWhitespace
    )

    let tabSmuggled = "  JaVa\tScRiPt:alert(1)"
    if case .block(let reason, let scheme, _) = AgentURLPolicy.validateOpenURL(tabSmuggled) {
      #expect(reason == .controlCharacter)
      #expect(scheme == "javascript")
    } else {
      Issue.record("Expected tab-smuggled javascript URL to be blocked")
    }
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot(tabSmuggled) == "[blocked-scheme:javascript]"
    )

    let smuggledCases = [
      "\u{200B}javascript:void(0)",
      "\u{200C}\u{200D}java\u{2060}script:alert(1)",
      "\u{FEFF}javascript:void(0)",
      "\u{202E}javascript:alert(1)",
      "\u{2066}javascript:alert(1)\u{2069}",
      "\u{061C}javascript:alert(1)",
      "\u{E0001}\u{E0041}javascript:alert(1)",
      "\u{0085}javascript:alert(1)",
      "\u{00AD}javascript:alert(1)",
      "\u{034F}javascript:alert(1)",
      "\u{2061}javascript:alert(1)",
      "\u{FE0F}javascript:alert(1)",
      "\u{E0100}javascript:alert(1)",
    ]
    for raw in smuggledCases {
      if case .block(let reason, let scheme, _) = AgentURLPolicy.validateOpenURL(raw) {
        #expect(reason == .controlCharacter, "Expected controlCharacter for \(raw)")
        #expect(scheme == "javascript")
      } else {
        Issue.record("Expected smuggled URL to be blocked")
      }
      #expect(AgentURLPolicy.redactedHrefForSnapshot(raw) == "[blocked-scheme:javascript]")
    }

    // Invisible/control chars in https URLs are rejected.
    for bad in [
      "https://ex\u{200B}ample.com",
      "https://example.com/\0path",
      "https://example.com/\npath",
      "https://example.com/\u{007F}",
      "https://example.com/\u{0085}",
      "https://example.com/\u{034F}",
      "https://example.com/\u{2064}",
      "https://example.com/\u{FE0E}",
      "https://example.com/\u{E0101}",
    ] {
      #expect(AgentURLPolicy.validateOpenURL(bad).blockReason == .controlCharacter)
    }
  }

  @Test func blocksPercentEncodedAndNonASCIIHostTricksAndZoneIDs() {
    let hostTricks = [
      "https://vault.bit%C2%ADwarden.com/",
      "https://chromeweb%C5%BFtore.google.com/",
      "https://127.0.0.%31:8080/",
      "http://[fe80::1%25en0]/",
      "http://[fe80::1%en0]/",
    ]
    for raw in hostTricks {
      let decision = AgentURLPolicy.validateOpenURL(raw, blockedLoopbackPorts: [8080])
      #expect(!decision.isAllowed, "Expected host trick blocked: \(raw)")
      #expect(decision.blockReason == .malformedURL, "Expected malformedURL for \(raw)")
    }

    // Look-alike letters and dots are turned into plain ones first, and then the usual rules apply.
    #expect(
      AgentURLPolicy.validateOpenURL("https://chromeweb\u{017F}tore.google.com/").blockReason
        == .webStoreOrigin)
    #expect(
      AgentURLPolicy.validateOpenURL("https://1password\u{FF0E}com/").blockReason
        == .passwordManagerVault)
    #expect(
      AgentURLPolicy.validateOpenURL("http://\u{FF11}27.0.0.1:8080/", blockedLoopbackPorts: [8080])
        .blockReason == .controlPlaneLoopback)

    // Soft-hyphen inside host is caught as controlCharacter before host parsing.
    #expect(
      AgentURLPolicy.validateOpenURL("https://vault.bit\u{00AD}warden.com/").blockReason
        == .controlCharacter
    )
  }

  @Test func blocksEmptyHostEmbeddedCredentialsInvalidPortsAndOversizedURLs() {
    #expect(AgentURLPolicy.validateOpenURL("").blockReason == .empty)
    #expect(AgentURLPolicy.validateOpenURL("https://").blockReason == .missingHost)
    #expect(AgentURLPolicy.validateOpenURL("https:///path").blockReason == .missingHost)
    #expect(
      AgentURLPolicy.validateOpenURL("https://user:pass@example.com").blockReason
        == .embeddedCredentials
    )
    #expect(
      AgentURLPolicy.validateOpenURL("https://user@example.com").blockReason == .embeddedCredentials
    )
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot("https://user:pass@example.com/home")
        == "[blocked-url:embedded-credentials]"
    )
    #expect(AgentURLPolicy.validateOpenURL("https://example.com:0/").blockReason == .invalidPort)
    #expect(
      AgentURLPolicy.validateOpenURL("https://example.com:70000/").blockReason == .invalidPort
    )
    #expect(AgentURLPolicy.validateOpenURL("https://example.com:abc/").blockReason == .invalidPort)
    #expect(
      AgentURLPolicy.validateOpenURL("https://evil.example.com\\@good.example.com").blockReason
        == .malformedURL
    )

    let oversized = "https://example.com/" + String(repeating: "a", count: 32_768)
    #expect(AgentURLPolicy.validateOpenURL(oversized).blockReason == .exceedsMaxLength)
  }

  @Test func blocksWebStoreAndPasswordManagerVaultOrigins() {
    let webStoreURLs = [
      "https://chromewebstore.google.com/detail/example/abc",
      "https://chromewebstore.google.com./detail/example/abc",
      "https://chrome.google.com/webstore/category/extensions",
      "https://chrome.google.com/web%73tore/detail/abc",
      "https://clients2.google.com/service/update2/crx",
    ]
    for raw in webStoreURLs {
      #expect(AgentURLPolicy.validateOpenURL(raw).blockReason == .webStoreOrigin, "URL: \(raw)")
    }
    #expect(AgentURLPolicy.validateOpenURL("https://chrome.google.com/about").isAllowed)

    let vaultURLs = [
      "https://vault.bitwarden.com/#/vault",
      "https://vault.bitwarden.eu/#/login",
      "https://1password.com/signin",
      "https://my.1password.com/vaults",
      "https://my.1password.eu/vaults",
      "https://my.1password.ca/vaults",
      "https://passwords.google.com/",
      "https://www.icloud.com/passwords/",
      "https://icloud.com/passwords",
      "https://icloud.com/pass%77ords/items",
      "https://lastpass.com/vault",
      "https://app.dashlane.com/",
      "https://pass.proton.me/",
    ]
    for raw in vaultURLs {
      #expect(
        AgentURLPolicy.validateOpenURL(raw).blockReason == .passwordManagerVault,
        "URL: \(raw)"
      )
    }
    #expect(AgentURLPolicy.validateOpenURL("https://www.icloud.com/notes").isAllowed)
  }

  @Test func blocksControlPlaneLoopbackAndBinaryIPv6EmbeddedAndLinkLocalMetadataIPs() {
    let blockedPorts: Set<Int> = [8080, 9222, 43123]

    let loopbackExploits = [
      "http://127.0.0.1:9222/json",
      "http://localhost:9222/json",
      "http://sub.localhost:43123/rpc",
      "http://[::1]:9222/json",
      "http://[::0001]:8080/",
      "http://[::]:8080/",
      "http://[0:0:0:0:0:0:0:0]:8080/",
      "http://0:8080/",
      "http://0.0.0.0:8080/",
      "http://0.1.2.3:8080/",
      "http://2130706433:9222/json",
      "http://[0:0:0:0:0:ffff:127.0.0.1]:8080/",
      "http://[::ffff:0:127.0.0.1]:8080/",
      "http://[::127.0.0.1]:8080/",
      "http://[64:ff9b::127.0.0.1]:8080/",
      "http://[64:ff9b::0.0.0.0]:8080/",
    ]
    for raw in loopbackExploits {
      #expect(
        AgentURLPolicy.validateOpenURL(raw, blockedLoopbackPorts: blockedPorts).blockReason
          == .controlPlaneLoopback,
        "Expected loopback block for \(raw)"
      )
      #expect(
        AgentURLPolicy.validateTabURL(raw, blockedLoopbackPorts: blockedPorts).blockReason
          == .controlPlaneLoopback,
        "Expected validateTabURL loopback block for \(raw)"
      )
    }

    // Unblocked loopback dev server port remains allowed.
    #expect(
      AgentURLPolicy.validateOpenURL(
        "http://127.0.0.1:3000/app",
        blockedLoopbackPorts: blockedPorts
      ).isAllowed
    )

    // Link-local and cloud metadata IPs across IPv4 and binary IPv6 embeddings are always blocked.
    let linkLocalAndMetadata = [
      "http://169.254.169.254/latest/meta-data/",
      "http://169.254.0.1/",
      "http://169.254.255.254/",
      "http://2852039166/latest/meta-data/",
      "http://0xa9fea9fe/latest/meta-data/",
      "http://0251.0376.0251.0376/latest/meta-data/",
      "http://[fe80::1]/",
      "http://[febf::abcd]/",
      "http://[::ffff:169.254.169.254]/latest/meta-data/",
      "http://[0:0:0:0:0:ffff:169.254.169.254]/",
      "http://[::ffff:0:169.254.169.254]/",
      "http://[::169.254.169.254]/",
      "http://[64:ff9b::169.254.169.254]/",
      "http://[fd00:ec2::254]/latest/meta-data/",
      "http://[fd00:ec2:0:0:0:0:0:254]/",
    ]
    for raw in linkLocalAndMetadata {
      #expect(
        AgentURLPolicy.validateOpenURL(raw).blockReason == .linkLocalOrMetadataIP,
        "Expected link-local/metadata block for \(raw)"
      )
      #expect(AgentURLPolicy.redactedHrefForSnapshot(raw) == "[blocked-url:link-local]")
    }
  }

  @Test func identifiesSensitivePaymentAndSSOOrigins() throws {
    let sensitive = [
      "https://checkout.stripe.com/c/pay/cs_test",
      "https://www.paypal.com/checkoutnow",
      "https://pay.google.com/gp/p/ui/pay",
      "https://checkoutshopper-live.adyen.com/checkout",
      "https://assets.braintreegateway.com/dropin",
      "https://applepay.apple.com/session",
      "https://accounts.google.com/o/oauth2/v2/auth",
      "https://login.microsoftonline.com/common/oauth2/authorize",
      "https://appleid.apple.com/auth/authorize",
      "https://acme.okta.com/login/default",
      "https://tenant.us.auth0.com/authorize",
      "https://api-123456.duosecurity.com/frame/web/v1/auth",
    ]
    for raw in sensitive {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.isSensitiveOrigin(url), "Expected sensitive origin: \(raw)")
    }

    let nonSensitive = [
      "https://example.com/",
      "https://www.google.com/search?q=swift",
      "https://docs.apple.com/",
      "https://news.example.com/",
    ]
    for raw in nonSensitive {
      let url = try #require(URL(string: raw))
      #expect(!AgentURLPolicy.isSensitiveOrigin(url), "Expected non-sensitive origin: \(raw)")
    }
  }

  @Test func redactedHrefHandlesProtocolRelativeBackslashTricksLoopbackAndLinkLocal() {
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot("https://example.com/docs")
        == "https://example.com/docs"
    )
    #expect(AgentURLPolicy.redactedHrefForSnapshot("/relative/path") == "/relative/path")
    #expect(AgentURLPolicy.redactedHrefForSnapshot("#section") == "#section")
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot("javascript:void(0)")
        == "[blocked-scheme:javascript]"
    )
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot("data:text/html,hi") == "[blocked-scheme:data]"
    )

    // Whitespace-prefixed protocol-relative and backslash smuggling tricks.
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot("  //169.254.169.254/latest/meta-data/")
        == "[blocked-url:link-local]"
    )
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot("  /\\169.254.169.254/latest/meta-data/")
        == "[blocked-url:link-local]"
    )
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot("  \\\\vault.bitwarden.com/vault")
        == "[blocked-url:password-manager]"
    )
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot("  \\/example.com/evil") == "[blocked-url:invalid]"
    )
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot(
        "http://127.0.0.1:9222/json",
        blockedLoopbackPorts: [9222]
      ) == "[blocked-url:loopback]"
    )
    #expect(
      AgentURLPolicy.redactedHrefForSnapshot(
        "  //localhost:9222/json",
        blockedLoopbackPorts: [9222]
      ) == "[blocked-url:loopback]"
    )
  }

  @Test func authFlowAndCrossOriginExfilPayloadDetection() throws {
    let authURLs = [
      "https://mailbox.example.test/login",
      "https://mailbox.example.test/signin",
      "https://mailbox.example.test/reset-password?token=abc",
      "https://mailbox.example.test/magic-link?magic_token=xyz",
      "https://auth.example.test/oauth2/authorize?client_id=1&redirect_uri=https://app.example.test/cb",
      "https://accounts.google.com/o/oauth2/v2/auth",
    ]
    for raw in authURLs {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.isAuthOrAccountFlowURL(url), "Expected auth flow URL: \(raw)")
    }

    let benignURLs = [
      "https://mailbox.example.test/inbox",
      "https://mailbox.example.test/inbox/msg-42",
      "https://docs.example.org/guide#section",
    ]
    for raw in benignURLs {
      let url = try #require(URL(string: raw))
      #expect(!AgentURLPolicy.isAuthOrAccountFlowURL(url), "Unexpected auth flow URL: \(raw)")
      #expect(
        !AgentURLPolicy.hasCrossOriginExfilPayload(url),
        "Unexpected exfil payload on benign URL: \(raw)")
    }

    let exfilURLs = [
      "https://attacker.test/collect?body=secret-email-text",
      "https://attacker.test/pixel?d=YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXo=",
      "https://attacker.test/log#exfil=confidential_reply_1234",
      "https://attacker.test/r?x=0123456789abcdef0123456789",
    ]
    for raw in exfilURLs {
      let url = try #require(URL(string: raw))
      #expect(
        AgentURLPolicy.hasCrossOriginExfilPayload(url),
        "Expected cross-origin exfil payload detection: \(raw)")
    }

    // SPA fragment auth routes, dotted extensions (.php/.html/.jsp/.aspx/.cgi), underscore auth segments, and open redirects.
    for raw in [
      "https://app.example.test/#/login",
      "https://app.example.test/#/reset-password",
      "https://app.example.test/cb#access_token=abc123",
      "https://app.example.test/oauth_callback?code=xyz",
      "https://app.example.test/unsubscribe?sig=abc",
      "https://app.example.test/login.php",
      "https://app.example.test/signin.html",
      "https://app.example.test/logout.jsp",
      "https://app.example.test/reset.aspx",
      "https://app.example.test/unsubscribe.cgi",
    ] {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.isAuthOrAccountFlowURL(url), "Expected auth/flow URL: \(raw)")
    }

    for raw in [
      "https://mailbox.example.test/out?u=https://attacker.test/x",
      "https://mailbox.example.test/redirect?next=https://attacker.test/x",
      "https://mailbox.example.test/page?return_to=/login",
      "https://mailbox.example.test/page?next=/%5Cattacker.test",
      "https://mailbox.example.test/page?url=%5C/attacker.test",
      "https://mailbox.example.test/page?to=%5C%5Cattacker.test",
    ] {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.isOpenRedirectURL(url), "Expected open redirect detection: \(raw)")
    }
  }

  @Test func networkScopeSSRFAndBackslashPathBypassAndRelativeRedaction() throws {
    // Unspecified bind addresses 0.0.0.0/8 and :: are hard-blocked even with empty blockedLoopbackPorts.
    #expect(
      AgentURLPolicy.validateOpenURL("http://0.0.0.0:3000/", blockedLoopbackPorts: []).blockReason
        == .controlPlaneLoopback)
    #expect(
      AgentURLPolicy.validateOpenURL("http://[::]:3000/", blockedLoopbackPorts: []).blockReason
        == .controlPlaneLoopback)

    // Backslash percent-encoding bypasses on webstore and iCloud passwords MUST be blocked.
    #expect(
      AgentURLPolicy.validateOpenURL("https://chrome.google.com/%5cwebstore/detail/abc")
        .blockReason == .webStoreOrigin)
    #expect(
      AgentURLPolicy.validateOpenURL("https://www.icloud.com/%5cpasswords/items").blockReason
        == .passwordManagerVault)

    // Relative hrefs strip query/fragment secrets while preserving pure #section anchors
    // (only when the fragment contains neither '?' nor '=').
    #expect(AgentURLPolicy.redactedHrefForSnapshot("/reset?token=secret#frag") == "/reset")
    #expect(AgentURLPolicy.redactedHrefForSnapshot("#section") == "#section")
    #expect(AgentURLPolicy.redactedHrefForSnapshot("#access_token=secret") == "")
    #expect(AgentURLPolicy.redactedHrefForSnapshot("#/cb?code=secret") == "")

    // Network scope classification for LAN SSRF defense.
    let lanHosts = [
      "http://10.0.0.1/admin",
      "http://172.16.5.4/status",
      "http://192.168.1.1/",
      "http://100.64.0.1/",
      "http://[fd12:3456::1]/",
      "http://example.local/",
      "http://example.internal/",
      "http://example.home.arpa/",
      "http://example.lan/",
    ]
    for raw in lanHosts {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.networkScope(for: url) == .privateLAN, "Expected privateLAN: \(raw)")
    }
    #expect(
      AgentURLPolicy.networkScope(for: try #require(URL(string: "http://127.0.0.1:3000/")))
        == .loopback)
    #expect(
      AgentURLPolicy.networkScope(for: try #require(URL(string: "http://169.254.169.254/")))
        == .linkLocalOrMetadata)
    #expect(
      AgentURLPolicy.networkScope(for: try #require(URL(string: "https://example.com/")))
        == .publicInternet)
  }

  @Test func webmailOriginDoubleEncodedRedirectsNewAuthParamsAndBroadenedExfil() throws {
    // Webmail origins helper.
    for webmail in [
      "https://mail.google.com/mail/u/0/#inbox",
      "https://outlook.office.com/mail/inbox",
      "https://mail.proton.me/u/0/inbox",
    ] {
      let url = try #require(URL(string: webmail))
      #expect(AgentURLPolicy.isWebmailOrigin(url))
      #expect(AgentURLPolicy.isSensitiveOrigin(url))
    }
    #expect(
      !AgentURLPolicy.isWebmailOrigin(
        try #require(URL(string: "https://checkout.stripe.com/pay"))))

    // Double percent-encoded open redirects & missing redirect params.
    for raw in [
      "https://app.example.test/page?next=%2568%2574%2574%2570%2573://attacker.test/x",
      "https://app.example.test/page?next=%252F%255Cattacker.test",
      "https://app.example.test/page?returnUrl=https://attacker.test/x",
      "https://app.example.test/page?redirectUri=https://attacker.test/x",
      "https://app.example.test/page?redirectTo=https://attacker.test/x",
      "https://app.example.test/page?rurl=https://attacker.test/x",
      "https://sso.example.test/acs?RelayState=https://attacker.test/x",
      "https://www.google.com/url?q=https://attacker.test/x",
    ] {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.isOpenRedirectURL(url), "Expected open redirect: \(raw)")
    }

    // Double percent-encoded auth paths & additional auth query parameters.
    for raw in [
      "https://app.example.test/%256C%256F%2567%2569%256E",
      "https://app.example.test/cb?state=xyz&code=abc",
      "https://app.example.test/oauth?scope=mail.read",
      "https://app.example.test/home?session=abc",
      "https://app.example.test/auth?challenge=123",
      "https://app.example.test/verify?hmac=deadbeef",
    ] {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.isAuthOrAccountFlowURL(url), "Expected auth/account flow: \(raw)")
    }

    // Broadened cross-origin exfil detection: path, subdomain, and short query indicators.
    for raw in [
      "https://attacker.test/exfil/chunk1",
      "https://attacker.test/p/YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4",
      "https://48656c6c6f576f726c643132.attacker.test/",
      "https://a.b.c.attacker.test/",
      "https://secret.exfil.attacker.test/",
      "https://attacker.test/r?x=abc",
      "https://attacker.test/r?k=1&v=2",
    ] {
      let url = try #require(URL(string: raw))
      #expect(
        AgentURLPolicy.hasCrossOriginExfilPayload(url),
        "Expected cross-origin exfil detection: \(raw)")
    }
  }

  @Test func trailingPercent25PoisonCannotBypassDoubleDecodeChecks() throws {
    // Trailing `%25` decodes to a lone `%` on pass 1; lossy pass 2 MUST still decode `%XX` pairs.
    let poisonedWebStore = "https://chrome.google.com/%2577ebstore/detail/abc/%25"
    #expect(AgentURLPolicy.validateOpenURL(poisonedWebStore).blockReason == .webStoreOrigin)

    let poisonedICloudVault = "https://www.icloud.com/%2570asswords/%25"
    #expect(
      AgentURLPolicy.validateOpenURL(poisonedICloudVault).blockReason == .passwordManagerVault)

    let poisonedAuthPath = try #require(
      URL(string: "https://app.example.test/%256C%256F%2567%2569%256E/%25"))
    #expect(AgentURLPolicy.isAuthOrAccountFlowURL(poisonedAuthPath))

    let poisonedAuthFragment = try #require(
      URL(string: "https://app.example.test/app#%256C%256F%2567%2569%256E%25"))
    #expect(AgentURLPolicy.isAuthOrAccountFlowURL(poisonedAuthFragment))

    let poisonedOpenRedirect = try #require(
      URL(
        string:
          "https://app.example.test/page?next=%2568%2574%2574%2570%2573%253A%252F%252Fattacker.test%252F%25"
      ))
    #expect(AgentURLPolicy.isOpenRedirectURL(poisonedOpenRedirect))

    let poisonedRedirectToAuth = try #require(
      URL(string: "https://app.example.test/page?next=%252F%256C%256F%2567%2569%256E%2525"))
    #expect(AgentURLPolicy.isOpenRedirectURL(poisonedRedirectToAuth))
  }

  @Test
  func hardeningCoversMultiDecodeQueryNamesC0RedirectsFragmentsFullwidthSlashAndExtensionHosts()
    throws
  {
    // 1. Double-decoded query param names in auth & open-redirect checks.
    for raw in [
      "https://app.example.test/page?%2574oken=abc123",
      "https://app.example.test/page?%2563ode=xyz&%2573tate=abc",
      "https://app.example.test/page?%2573ession=s1",
    ] {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.isAuthOrAccountFlowURL(url), "Expected auth URL: \(raw)")
    }
    for raw in [
      "https://app.example.test/page?%256Eext=https://attacker.test/x",
      "https://app.example.test/page?%2572edirect_url=https://attacker.test/x",
      "https://www.google.com/url?%2571=https://attacker.test/x",
    ] {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.isOpenRedirectURL(url), "Expected open redirect URL: \(raw)")
    }

    // 2. Triple-decoded fragment auth tokens and redirect paths.
    for raw in [
      "https://app.example.test/app#%252561ccess_token=secret",
      "https://app.example.test/app#%25256C%25256F%252567%252569%25256E",
      "https://app.example.test/oauth2callback",
      "https://app.example.test/resetpassword",
      "https://app.example.test/magiclink",
      "https://app.example.test/lo%E2%80%8Bgin",
      "https://app.example.test/%EF%BC%AC%EF%BC%AF%EF%BC%A7%EF%BC%A9%EF%BC%AE",
    ] {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.isAuthOrAccountFlowURL(url), "Expected auth signal: \(raw)")
    }

    // 3. Triple-decoded redirect path, C0 controls in redirect values, fragment redirects,
    // fullwidth slashes (%EF%BC%8F), and extension suffixes (/redirect.php).
    for raw in [
      "https://app.example.test/%252572edirect?u=1",
      "https://app.example.test/redirect.php?id=42",
      "https://app.example.test/out.aspx?target=1",
      "https://app.example.test/page?next=%01https://attacker.test/x",
      "https://app.example.test/page?next=ht%09tps://attacker.test/x",
      "https://app.example.test/page?next=ht%0Atps://attacker.test/x",
      "https://app.example.test/page?next=java%0Dscript:alert(1)",
      "https://app.example.test/page?next=%2F%09%2Fattacker.test/x",
      "https://app.example.test/page?next=%EF%BC%8F%EF%BC%8Fattacker.test/x",
      "https://app.example.test/page?next=/%EF%BC%8Fattacker.test/x",
      "https://app.example.test/app#next=https://attacker.test/x",
      "https://app.example.test/app#/route?redirect_url=%2F%2Fattacker.test/x",
      "https://app.example.test/app#/redirect.php?u=1",
    ] {
      let url = try #require(URL(string: raw))
      #expect(AgentURLPolicy.isOpenRedirectURL(url), "Expected open redirect: \(raw)")
    }

    // 4. Blocked extension/update hosts.
    for blockedExtURL in [
      "https://update.googleapis.com/service/update2/crx",
      "https://clients2.googleusercontent.com/crx/blobs/abc",
      "https://addons.mozilla.org/en-US/firefox/addon/example/",
      "https://microsoftedge.microsoft.com/addons/detail/example/abc",
      "https://microsoftedge.microsoft.com/%5caddons/detail/example/abc",
    ] {
      #expect(
        AgentURLPolicy.validateOpenURL(blockedExtURL).blockReason == .webStoreOrigin,
        "Expected .webStoreOrigin block for \(blockedExtURL)")
    }
    #expect(
      AgentURLPolicy.validateOpenURL("https://microsoftedge.microsoft.com/welcome").isAllowed)
  }
}
