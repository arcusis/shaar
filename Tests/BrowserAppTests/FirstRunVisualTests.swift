// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import XCTest

@testable import ArcusisBrowser

@MainActor
final class FirstRunVisualTests: XCTestCase {
  func testProgressIndicatorAnnouncesCurrentStep() {
    XCTAssertEqual(
      FirstRunSetupView.progressAccessibilityLabel(for: .space),
      SettingsL10n.format("Step %d of %d", .integer(4), .integer(FirstRunStep.allCases.count)))
  }

  func testCurrentStepTitleIsVoiceOverHeading() {
    XCTAssertTrue(FirstRunSetupView.stepHeadingTraits.contains(.isHeader))
  }

  func testEveryStepRendersOffscreenInLightAndDark() throws {
    let output = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: output) }

    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      for step in FirstRunStep.allCases {
        let destination = output.appending(path: "\(step.rawValue)-\(appearance.rawValue).png")
        let image = try VisualCapture.renderOffscreen(
          FirstRunSetupView(
            store: BrowserStore.preview(showCommand: false), location: .installed,
            initialStep: step, onFinish: {}),
          size: NSSize(width: 760, height: 500), appearance: appearance, to: destination)
        XCTAssertEqual(image.pixelsWide, 760)
        XCTAssertEqual(image.pixelsHigh, 500)
        XCTAssertGreaterThan(try Data(contentsOf: destination).count, 50_000)
      }
    }
  }

  func testDiskImageGuidanceRendersOffscreen() throws {
    let destination = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: destination) }
    let image = try VisualCapture.renderOffscreen(
      FirstRunSetupView(
        store: BrowserStore.preview(showCommand: false), location: .diskImage,
        onFinish: {}),
      size: NSSize(width: 760, height: 500), appearance: .aqua, to: destination)
    XCTAssertEqual(image.pixelsWide, 760)
    XCTAssertGreaterThan(try Data(contentsOf: destination).count, 50_000)
  }

  func testBrandPanelFillsTheTitleBar() throws {
    let output = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: output) }
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      let window = FirstRunSetupWindow(
        store: BrowserStore.preview(showCommand: false), marker: output, location: .installed
      ).window
      window.appearance = NSAppearance(named: appearance)
      defer { window.close() }
      let host = try XCTUnwrap(window.contentView)
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
      host.layoutSubtreeIfNeeded()
      XCTAssertGreaterThan(host.safeAreaInsets.top, 0, "The window has a title bar to fill")

      let image = try VisualCapture.render(host, to: output)
      let panelColumn = BrowserLanguage.currentLaunchLanguage.isRightToLeft ? 620 : 140
      for row in [2, Int(host.safeAreaInsets.top) - 2, Int(host.safeAreaInsets.top) + 2] {
        let color = try XCTUnwrap(
          image.colorAt(x: panelColumn, y: row)?.usingColorSpace(.deviceRGB))
        XCTAssertLessThan(color.redComponent, 0.25, "\(appearance.rawValue), row \(row)")
        XCTAssertGreaterThan(color.greenComponent, color.redComponent + 0.05)
      }
    }
  }
}
