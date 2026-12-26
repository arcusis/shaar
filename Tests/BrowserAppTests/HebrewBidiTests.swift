// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

@MainActor
final class HebrewBidiTests: XCTestCase {
  func testHostSummariesSeparatePatternsFromLocalizedDescriptions() {
    XCTAssertNil(ExtensionSiteAccessMenu.hostSummary([]))
    for hosts in [["<all_urls>"], ["*://*/*"], ["http://*/*", "https://*/*"]] {
      XCTAssertEqual(ExtensionSiteAccessMenu.hostSummary(hosts), .allWebsites)
    }
    XCTAssertEqual(
      ExtensionSiteAccessMenu.hostSummary(["https://a.test/*", "*://b.test/*", "*://c.test/*"]),
      .patterns("https://a.test/*, *://b.test/* +1"))
  }

  func testHostPatternsKeepTheirLeftToRightPresentationInHebrew() throws {
    let summary = try XCTUnwrap(
      ExtensionSiteAccessMenu.hostSummary(["https://*.example.test/*", "http://localhost:3000/*"]))
    let size = NSSize(width: 440, height: 32)
    let view = summary.frame(width: size.width, height: size.height).background(Color.white)
    let ltr = try VisualCapture.pngOffscreen(
      view.environment(\.layoutDirection, .leftToRight), size: size)
    let rtl = try VisualCapture.pngOffscreen(
      view.environment(\.layoutDirection, .rightToLeft), size: size)
    XCTAssertEqual(rtl, ltr)
  }

  func testOriginsAndSelectorsPreserveTheirPunctuation() {
    let origin = "https://[::1]:8443"
    XCTAssertEqual(JavaScriptDialogSheet.formattedOrigin(origin), "[::1]:8443")
    XCTAssertEqual(PageAddressField.displayAddress(for: URL(string: origin)), "[::1]:8443")
    XCTAssertEqual(JavaScriptDialogSheet.formattedOrigin("https://[::1]"), "[::1]")
    XCTAssertEqual(JavaScriptDialogSheet.formattedOrigin("http://[::1]:3000"), "http://[::1]:3000")
    for value in ["[::1]:8443", ":3000", "⌘T", "⌘Z", "⌘F", #"a[title="בית"]:nth-child(2)"#] {
      XCTAssertEqual(InspectorDetailsL10n.ltr(value), "\u{2066}\(value)\u{2069}")
    }
  }

  func testStylesheetFallbackKeepsTheIdentifierAndLineTogether() {
    let source = "Stylesheet style-sheet-12:34"
    let label = InspectorRule.displaySource(source)
    if BrowserLanguage.currentLaunchLanguage.isRightToLeft {
      XCTAssertEqual(label, "גיליון סגנונות \u{2068}style-sheet-12:34\u{2069}")
    } else {
      XCTAssertEqual(label, source)
    }
    let url = "https://example.test:8080/main.css:34"
    XCTAssertEqual(InspectorRule.displaySource(url), url)
    XCTAssertEqual(
      InspectorStylesView.sourceLayoutDirection(for: url, inherited: .rightToLeft), .leftToRight)
    XCTAssertEqual(
      InspectorStylesView.sourceLayoutDirection(for: "main.css:34", inherited: .rightToLeft),
      .leftToRight)
    if BrowserLanguage.currentLaunchLanguage.isRightToLeft {
      for localized in [source, "Inline overrides", "Browser default", "Source unavailable"] {
        XCTAssertEqual(
          InspectorStylesView.sourceLayoutDirection(for: localized, inherited: .rightToLeft),
          .rightToLeft, localized)
      }
    }
  }

  func testPrivateWindowFailureHasAHebrewTranslation() {
    XCTAssertEqual(
      BrowserLocalization.string(
        "The private window context could not be created.", table: "Shell", language: .hebrew),
      "לא ניתן ליצור סביבת גלישה לחלון הפרטי.")
  }

  func testForwardSymbolsAreAvailable() {
    for name in ["chevron.forward", "arrow.up.forward.square"] {
      XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
    }
  }
}
