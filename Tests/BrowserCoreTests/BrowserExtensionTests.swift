// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Foundation
import Testing

@Test func extensionMetadataRejectsInvalidIDsAndUnboundedConsent() throws {
  #expect(
    BrowserExtension(id: String(repeating: "z", count: 32), name: "Example", version: "1") == nil)
  #expect(
    BrowserExtension(id: String(repeating: "a", count: 31), name: "Example", version: "1") == nil)
  #expect(BrowserExtension(id: String(repeating: "a", count: 32), name: "  ", version: "1") == nil)
  #expect(
    BrowserExtension(id: String(repeating: "a", count: 32), name: "Example\nInjected", version: "1")
      == nil)
  let hebrewName = try #require(
    BrowserExtension(
      id: String(repeating: "a", count: 32), name: "\u{2068}שלום\u{2069}", version: "1"))
  #expect(hebrewName.name == "שלום")
  #expect(ExtensionInstallKind(rawValue: "external") == nil)
  #expect(ExtensionInstallKind(rawValue: "other") == nil)
  let browserExtension = try #require(
    BrowserExtension(id: String(repeating: "a", count: 32), name: "Example", version: "1"))
  let bidiPermission = try #require(
    ExtensionInstallRequest(
      id: "install1", profileID: UUID(), tabID: UUID(),
      sourceURL: URL(string: "https://example.com")!,
      browserExtension: browserExtension, kind: .install,
      permissions: ["Site access: \u{200F}https://example.com/*\u{202C}"]))
  #expect(bidiPermission.permissions == ["Site access: https://example.com/*"])
  let oversized = ExtensionInstallRequest(
    id: "install1", profileID: UUID(), tabID: UUID(),
    sourceURL: URL(string: "https://example.com")!,
    browserExtension: browserExtension, kind: .install,
    permissions: [String(repeating: "x", count: 8193)])
  #expect(oversized == nil)
  let controlPermission = ExtensionInstallRequest(
    id: "install1", profileID: UUID(), tabID: UUID(),
    sourceURL: URL(string: "https://example.com")!,
    browserExtension: browserExtension, kind: .install, permissions: ["tabs\nInjected label"])
  #expect(controlPermission == nil)
  let unsafe = ExtensionInstallRequest(
    id: "install1", profileID: UUID(), tabID: UUID(),
    sourceURL: URL(string: "javascript:alert(1)")!,
    browserExtension: browserExtension, kind: .install, permissions: [])
  #expect(unsafe == nil)
}

@Test func installKindsMapEngineValuesToConsentActions() {
  #expect(ExtensionInstallKind(rawValue: "re-enable") == .reenable)
  #expect(ExtensionInstallKind.install.actionTitle == "Add extension")
  #expect(ExtensionInstallKind.permissions.actionTitle == "Allow permissions")
  #expect(ExtensionInstallKind.reenable.actionTitle == "Enable extension")
  #expect(ExtensionInstallKind.repair.actionTitle == "Repair extension")
}

@Test func extensionIDsUseChromiumAlphabetAndLength() {
  #expect(BrowserExtension.isValidID("abcdefghijklmnopabcdefghijklmnop"))
  #expect(!BrowserExtension.isValidID("ABCDEFGHIJKLMNOPABCDEFGHIJKLMNOP"))
  #expect(!BrowserExtension.isValidID(String(repeating: "q", count: 32)))
  #expect(!BrowserExtension.isValidID(String(repeating: "a", count: 33)))
  #expect(
    BrowserExtension(
      id: String(repeating: "a", count: 32), name: "Example",
      version: String(repeating: "1", count: 129)) == nil)
}

@Test func permissionRequestsAcceptOwnExtensionOriginButInstallRequiresWebURL() throws {
  let id = "abcdefghijklmnopabcdefghijklmnop"
  let ext = try #require(BrowserExtension(id: id, name: "Bitwarden", version: "2026.1.0"))
  let ownPopup = try #require(URL(string: "chrome-extension://\(id)/popup/index.html"))
  let otherPopup = try #require(
    URL(string: "chrome-extension://bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/popup/index.html"))

  #expect(
    ExtensionInstallRequest(
      id: "req-1", profileID: UUID(), tabID: UUID(), sourceURL: ownPopup,
      browserExtension: ext, kind: .permissions, permissions: ["Read your browsing history"])
      != nil)
  #expect(
    ExtensionInstallRequest(
      id: "req-2", profileID: UUID(), tabID: UUID(), sourceURL: ownPopup,
      browserExtension: ext, kind: .install, permissions: []) == nil)
  #expect(
    ExtensionInstallRequest(
      id: "req-3", profileID: UUID(), tabID: UUID(), sourceURL: otherPopup,
      browserExtension: ext, kind: .permissions, permissions: []) == nil)
}
