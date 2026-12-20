// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct DefaultBrowserServiceTests {
  @Test func firstRunDefaultBrowserFailureUsesHebrewRecoveryCopy() {
    #expect(
      FirstRunSetupView.defaultBrowserFailure(language: .hebrew)
        == "לא ניתן להגדיר את האפליקציה כדפדפן ברירת המחדל.")
  }

  @Test func bundleWithoutAnIdentifierIsNeverReportedAsDefault() {
    let application = FileManager.default.temporaryDirectory
      .appending(path: "Missing-\(UUID().uuidString).app")

    #expect(!DefaultBrowserService.isDefault(application: application))
  }

  @Test func makeDefaultSkipsHttpsWhenHttpAlreadyUpdatesBothSchemes() async throws {
    let shaar = URL(fileURLWithPath: "/Applications/Shaar.app")
    let safari = URL(fileURLWithPath: "/Applications/Safari.app")
    let identifiers = [shaar: "com.arcusis.browser", safari: "com.apple.Safari"]
    var handlers = ["http": safari, "https": safari]
    var requestedSchemes: [String] = []

    try await DefaultBrowserService.makeDefault(
      application: shaar,
      handlerForURL: { url in url.scheme.flatMap { handlers[$0] } },
      bundleIdentifier: { identifiers[$0] },
      setDefaultForScheme: { app, scheme in
        requestedSchemes.append(scheme)
        if scheme == "http" {
          handlers["http"] = app
          handlers["https"] = app
        } else {
          throw CocoaError(.fileWriteUnknown)
        }
      }
    )

    #expect(requestedSchemes == ["http"])
    #expect(
      DefaultBrowserService.isDefault(
        application: shaar,
        handlerForURL: { url in url.scheme.flatMap { handlers[$0] } },
        bundleIdentifier: { identifiers[$0] }))
  }

  @Test func makeDefaultSucceedsWhenSchemeErrorLeavesShaarAsDefault() async throws {
    let shaar = URL(fileURLWithPath: "/Applications/Shaar.app")
    let safari = URL(fileURLWithPath: "/Applications/Safari.app")
    let identifiers = [shaar: "com.arcusis.browser", safari: "com.apple.Safari"]
    var handlers = ["http": safari, "https": safari]
    var requestedSchemes: [String] = []

    try await DefaultBrowserService.makeDefault(
      application: shaar,
      handlerForURL: { url in url.scheme.flatMap { handlers[$0] } },
      bundleIdentifier: { identifiers[$0] },
      setDefaultForScheme: { app, scheme in
        requestedSchemes.append(scheme)
        handlers["http"] = app
        handlers["https"] = app
        throw CocoaError(.fileWriteUnknown)
      }
    )

    #expect(requestedSchemes == ["http"])
    #expect(
      DefaultBrowserService.isDefault(
        application: shaar,
        handlerForURL: { url in url.scheme.flatMap { handlers[$0] } },
        bundleIdentifier: { identifiers[$0] }))
  }

  @Test func makeDefaultSetsHttpsWhenHttpOnlyUpdatesHttp() async throws {
    let shaar = URL(fileURLWithPath: "/Applications/Shaar.app")
    let safari = URL(fileURLWithPath: "/Applications/Safari.app")
    let identifiers = [shaar: "com.arcusis.browser", safari: "com.apple.Safari"]
    var handlers = ["http": safari, "https": safari]
    var requestedSchemes: [String] = []

    try await DefaultBrowserService.makeDefault(
      application: shaar,
      handlerForURL: { url in url.scheme.flatMap { handlers[$0] } },
      bundleIdentifier: { identifiers[$0] },
      setDefaultForScheme: { app, scheme in
        requestedSchemes.append(scheme)
        handlers[scheme] = app
      }
    )

    #expect(requestedSchemes == ["http", "https"])
    #expect(
      DefaultBrowserService.isDefault(
        application: shaar,
        handlerForURL: { url in url.scheme.flatMap { handlers[$0] } },
        bundleIdentifier: { identifiers[$0] }))
  }

  @Test func makeDefaultThrowsWhenUserRefusesAndHandlerUnchanged() async {
    let shaar = URL(fileURLWithPath: "/Applications/Shaar.app")
    let safari = URL(fileURLWithPath: "/Applications/Safari.app")
    let identifiers = [shaar: "com.arcusis.browser", safari: "com.apple.Safari"]
    let handlers = ["http": safari, "https": safari]
    var requestedSchemes: [String] = []

    await #expect(throws: CocoaError.self) {
      try await DefaultBrowserService.makeDefault(
        application: shaar,
        handlerForURL: { url in url.scheme.flatMap { handlers[$0] } },
        bundleIdentifier: { identifiers[$0] },
        setDefaultForScheme: { _, scheme in
          requestedSchemes.append(scheme)
          throw CocoaError(.userCancelled)
        }
      )
    }

    #expect(requestedSchemes == ["http"])
    #expect(
      !DefaultBrowserService.isDefault(
        application: shaar,
        handlerForURL: { url in url.scheme.flatMap { handlers[$0] } },
        bundleIdentifier: { identifiers[$0] }))
  }

  @Test func makeDefaultSkipsAllSchemesWhenAlreadyDefault() async throws {
    let shaar = URL(fileURLWithPath: "/Applications/Shaar.app")
    let identifiers = [shaar: "com.arcusis.browser"]
    let handlers = ["http": shaar, "https": shaar]
    var requestedSchemes: [String] = []

    try await DefaultBrowserService.makeDefault(
      application: shaar,
      handlerForURL: { url in url.scheme.flatMap { handlers[$0] } },
      bundleIdentifier: { identifiers[$0] },
      setDefaultForScheme: { _, scheme in
        requestedSchemes.append(scheme)
      }
    )

    #expect(requestedSchemes.isEmpty)
  }
}
