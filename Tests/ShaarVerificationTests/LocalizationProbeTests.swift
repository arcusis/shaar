// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import BrowserTestSupport
import Foundation
import Testing

@testable import ShaarVerification

@Suite struct LocalizationProbeTests {
  @Test @MainActor func languageDispatchPersistsOnlyForOwnedFixtureApplications() throws {
    let application = "com.arcusis.localization-fixture.\(UUID().uuidString)"
    try withTemporaryDefaults { defaults, domain in
      for (arguments, identifier) in [
        ([String](), Optional(application)),
        (["--probe-store-language"], Optional(application)),
        (["--probe-store-language", "fr"], Optional(application)),
        (["--probe-store-language", "he"], Optional("com.arcusis.browser")),
        (["--probe-store-language", "he"], nil),
      ] {
        #expect(
          ShaarVerificationMain.storeLanguage(
            arguments: arguments, bundleIdentifier: identifier, defaults: defaults,
            domainName: domain) == nil)
        #expect(defaults.persistentDomain(forName: domain)?.isEmpty != false)
      }
      defaults.set(["he"], forKey: "AppleLanguages")
      for selection in [BrowserLanguage.english, .hebrew, .systemDefault] {
        #expect(
          ShaarVerificationMain.storeLanguage(
            arguments: ["probe", "--probe-store-language", selection.rawValue],
            bundleIdentifier: application, defaults: defaults, domainName: domain) == 0)
        #expect(defaults.string(forKey: BrowserLanguage.selectionDefaultsKey) == selection.rawValue)
        #expect(
          defaults.stringArray(forKey: "AppleLanguages") == [selection == .english ? "en" : "he"])
      }
    }
  }

  private func evidence(_ language: BrowserLanguage) -> [String: Any] {
    [
      "language": language.localeIdentifier,
      "languages": [language.localeIdentifier, "fr"],
      "htmlLanguage": language.localeIdentifier,
      "htmlDirection": language.isRightToLeft ? "rtl" : "ltr",
    ]
  }

  @Test(arguments: BrowserLanguage.allCases)
  func acceptsMatchingNavigatorAndDocument(language: BrowserLanguage) throws {
    let checks = try LocalizationProbe.validate(evidence(language), language: language)
    #expect(checks.count == 2)
    #expect(checks[0].contains(language.localeIdentifier))
    #expect(checks[1].contains(language.isRightToLeft ? "rtl" : "ltr"))
  }

  @Test(arguments: BrowserLanguage.supported)
  func acceptsRegionalNavigatorLanguage(language: BrowserLanguage) throws {
    var value = evidence(language)
    let regional = language == .hebrew ? "he-IL" : "en-US"
    value["language"] = regional
    value["languages"] = [regional, language.localeIdentifier]
    #expect(try LocalizationProbe.validate(value, language: language).count == 2)
  }

  @Test func rejectsMalformedAndIncompleteEvidence() {
    #expect(throws: LocalizationProbeError.self) {
      try LocalizationProbe.validate([], language: .hebrew)
    }
    for key in ["language", "languages", "htmlLanguage", "htmlDirection"] {
      var value = evidence(.hebrew)
      value.removeValue(forKey: key)
      #expect(throws: LocalizationProbeError.self) {
        try LocalizationProbe.validate(value, language: .hebrew)
      }
      value[key] = 17
      #expect(throws: LocalizationProbeError.self) {
        try LocalizationProbe.validate(value, language: .hebrew)
      }
    }
  }

  @Test func rejectsWrongPrimaryLanguageAndDocumentDirection() {
    for (key, value): (String, Any) in [
      ("language", "en"), ("languages", ["en", "he"]), ("languages", [String]()),
      ("htmlLanguage", "en"), ("htmlDirection", "ltr"),
    ] {
      var payload = evidence(.hebrew)
      payload[key] = value
      #expect(throws: LocalizationProbeError.self) {
        try LocalizationProbe.validate(payload, language: .hebrew)
      }
    }
  }

  @Test func scenarioDocumentRequiresThisScenarioURL() throws {
    let base = "http://127.0.0.1:8123/?language="
    let fixture = try #require(URL(string: base + "he&phase=restart&case=system-restores"))
    let current: [String: Any] = ["url": fixture.absoluteString, "fixture": "v1"]
    #expect(LocalizationProbe.isScenarioDocument(current, fixture: fixture))
    for payload: Any in [
      "invalid", [String: Any](),
      // The restored tab still shows the previous scenario's authored fixture.
      ["url": base + "en&phase=restart&case=english-over-macos-hebrew", "fixture": "v1"],
      ["url": fixture.absoluteString],
      ["url": fixture.absoluteString, "fixture": "v2"],
      ["url": "about:blank", "fixture": "v1"],
    ] {
      #expect(!LocalizationProbe.isScenarioDocument(payload, fixture: fixture))
    }
  }

  @Test func internalUIWaitsForNavigationAndPopulatedMetadata() throws {
    #expect(throws: LocalizationProbeError.self) {
      try LocalizationProbe.validateInternalUI("invalid", language: .hebrew)
    }
    for payload: [String: Any] in [
      [:], ["url": "about:blank"], ["url": "https://example.invalid/"],
      ["url": "chrome://version/"],
      ["url": "chrome://version.attacker.invalid/", "language": "he", "direction": "rtl"],
      ["url": "chrome://version/", "language": "", "direction": ""],
    ] {
      #expect(try LocalizationProbe.validateInternalUI(payload, language: .hebrew) == nil)
    }
  }

  @Test(arguments: BrowserLanguage.allCases)
  func internalUIAcceptsRegionalLanguageAndOptionalMetadata(language: BrowserLanguage) throws {
    let direction = language.isRightToLeft ? "rtl" : "ltr"
    for metadata in [
      ["language": "\(language.localeIdentifier)-\(language.isRightToLeft ? "IL" : "US")"],
      ["direction": direction],
      ["language": language.localeIdentifier, "direction": direction],
    ] {
      var payload = metadata
      payload["url"] = "chrome://version/"
      let result = try LocalizationProbe.validateInternalUI(payload, language: language)
      #expect(result?.contains("chrome://version/") == true)
    }
  }

  @Test func internalUIRejectsWrongLanguageOrDirection() {
    for metadata in [
      ["language": "en-US", "direction": "rtl"],
      ["language": "he", "direction": "ltr"],
      ["language": "en"], ["direction": "ltr"],
    ] {
      var payload = metadata
      payload["url"] = "chrome://version/"
      #expect(throws: LocalizationProbeError.self) {
        try LocalizationProbe.validateInternalUI(payload, language: .hebrew)
      }
    }
  }

  @Test func failuresExplainObservedContractMismatch() {
    #expect(
      LocalizationProbeError.malformedEvidence.errorDescription
        == "Localization evidence payload is malformed.")
    #expect(
      LocalizationProbeError.navigatorLanguage(expected: "he", actual: "en").errorDescription
        == "Expected navigator language he, received en.")
    #expect(
      LocalizationProbeError.documentLanguage(expected: "he", direction: "rtl").errorDescription
        == "Expected document lang/dir he/rtl.")
  }
}
