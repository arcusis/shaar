// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct PageAddressFieldTests {
  @Test func compactAddressDistinguishesPortsAndIPv6() {
    #expect(
      PageAddressField.displayAddress(for: URL(string: "http://localhost:3000/path"))
        == "localhost:3000")
    #expect(
      PageAddressField.displayAddress(for: URL(string: "http://localhost:4000/"))
        == "localhost:4000")
    #expect(
      PageAddressField.displayAddress(for: URL(string: "http://[::1]:8080/"))
        == "[::1]:8080")
    #expect(
      PageAddressField.displayAddress(for: URL(string: "https://example.com/")) == "example.com")
    #expect(
      PageAddressField.displayAddress(for: URL(string: "view-source:https://example.com/a"))
        == "view-source:example.com")
    #expect(PageAddressField.displayAddress(for: nil) == nil)
  }

  @Test func localFileAddressAndAccessibilityLabelShowFilenameOnlyIncludingHebrew() throws {
    let englishFile = URL(fileURLWithPath: "/tmp/fixture/PrivateDocs/report.docx")
    #expect(PageAddressField.displayAddress(for: englishFile) == "report.docx")
    let englishLabel = PageAddressField.accessibilityLabel(for: englishFile)
    #expect(englishLabel.contains("report.docx"))
    #expect(!englishLabel.contains("PrivateDocs"))
    #expect(!englishLabel.contains("file://"))

    let hebrewFile = URL(fileURLWithPath: "/tmp/fixture/תיקייה-סודית/דוח-רבעוני.docx")
    #expect(PageAddressField.displayAddress(for: hebrewFile) == "דוח-רבעוני.docx")
    let hebrewLabel = PageAddressField.accessibilityLabel(for: hebrewFile)
    #expect(hebrewLabel.contains("דוח-רבעוני.docx"))
    #expect(!hebrewLabel.contains("תיקייה-סודית"))
    #expect(!hebrewLabel.contains("/tmp/fixture"))

    let encodedHebrew = try #require(
      URL(
        string:
          "file:///tmp/fixture/%D7%AA%D7%99%D7%A7%D7%99%D7%99%D7%94/%D7%93%D7%95%D7%97.docx"))
    #expect(PageAddressField.displayAddress(for: encodedHebrew) == "דוח.docx")
    let encodedLabel = PageAddressField.accessibilityLabel(for: encodedHebrew)
    #expect(encodedLabel.contains("דוח.docx"))
    #expect(!encodedLabel.contains("file://"))

    let readme = URL(fileURLWithPath: "/tmp/fixture/repo/README")
    #expect(PageAddressField.displayAddress(for: readme) == "README")
  }
}
