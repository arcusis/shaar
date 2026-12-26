// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import XCTest

@testable import ArcusisBrowser

@MainActor
final class FirstRunVisualTests: XCTestCase {
  func testProgressIsOneSpokenValue() {
    XCTAssertEqual(
      OnboardingProgress.label(number: 2, count: 4, language: .english), "Step 2 of 4")
    XCTAssertEqual(
      OnboardingProgress.label(number: 2, count: 4, language: .hebrew), "שלב 2 מתוך 4")
  }

  func testTheTitleOfAStepIsAHeading() {
    XCTAssertTrue(OnboardingHeading.traits.contains(.isHeader))
  }

  func testEveryStepIsDrawnInLightAndDark() throws {
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      for step in FirstRunStep.allCases {
        try draw(step, appearance: appearance)
      }
    }
  }

  func testEveryStepIsDrawnFromTheRight() throws {
    for step in FirstRunStep.allCases {
      try draw(step, direction: .rightToLeft)
    }
  }

  func testTheDiskImageShowsHowToInstall() throws {
    try draw(.welcome, location: .diskImage)
    try draw(.profile, location: .diskImage)
  }

  func testTheStepWithAnImportThatWasFoundIsDrawn() throws {
    let browserImport = try BrowserImportExample.model()
    browserImport.show(BrowserImportExample.profiles(["Ada", "Studio"]))
    try draw(.importData, browserImport: browserImport, name: "import-found")
    browserImport.bringOver()
    try draw(.importData, browserImport: browserImport, name: "import-arrived")
  }

  /// With SHAAR_SETUP_CAPTURE the pictures stay in that folder.
  private func draw(
    _ step: FirstRunStep, location: FirstRunLocation = .installed,
    browserImport: BrowserImportModel? = nil, name: String? = nil,
    appearance: NSAppearance.Name = .aqua, direction: LayoutDirection = .leftToRight
  ) throws {
    let model = FirstRunSetupModel(
      store: BrowserStore(), location: location,
      browserImport: try browserImport ?? BrowserImportExample.model(), step: step)
    let capture = ProcessInfo.processInfo.environment["SHAAR_SETUP_CAPTURE"]
    let folder = capture.map { URL(filePath: $0) } ?? FileManager.default.temporaryDirectory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let look = [
      name ?? "\(step.rawValue + 1)-\(step)", location == .installed ? nil : "\(location)",
      appearance == .aqua ? "light" : "dark", direction == .leftToRight ? nil : "mirrored",
    ].compactMap(\.self).joined(separator: "-")
    let file = folder.appending(path: "setup-\(look).png")
    defer { if capture == nil { try? FileManager.default.removeItem(at: file) } }
    let image = try VisualCapture.renderOffscreen(
      FirstRunSetupView(model: model).environment(\.layoutDirection, direction),
      size: FirstRunSetupView.size, appearance: appearance, to: file)
    XCTAssertEqual(image.size, FirstRunSetupView.size)
    XCTAssertGreaterThan(try Data(contentsOf: file).count, 10_000, look)
  }
}
