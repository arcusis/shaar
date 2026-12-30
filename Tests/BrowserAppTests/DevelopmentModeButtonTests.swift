// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Foundation
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Test @MainActor func developmentLabelShowsDetectedFrameworkAndPort() async throws {
  let page = DevelopmentPage.detect(
    url: URL(string: "http://localhost:5173/dashboard")!,
    markers: .init(resourcePaths: ["/@vite/client"]))
  for direction in [LayoutDirection.leftToRight, .rightToLeft] {
    let view = DevelopmentModeLabel(page: page)
      .frame(width: 200, height: 36)
      .background(Color.white)
      .environment(\.colorScheme, .light)
      .environment(\.layoutDirection, direction)
    let imageURL = FileManager.default.temporaryDirectory.appending(
      path: "development-mode-label-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: imageURL) }

    _ = try VisualCapture.renderOffscreen(
      view, size: NSSize(width: 200, height: 36), appearance: .aqua, to: imageURL)
    let visibleText = try await VisualTextRecognition.lines(in: imageURL).joined(separator: " ")
    let normalized = visibleText.replacingOccurrences(of: " ", with: "")
    #expect(normalized.contains("Vite:5173"), "\(direction): \(visibleText)")
  }
}

@Test @MainActor func compactDevelopmentLabelMatchesToolbarIconMetrics() throws {
  let page = DevelopmentPage.detect(url: URL(string: "http://localhost:3000/")!)
  for active in [false, true] {
    let view = DevelopmentModeLabel(page: page, compact: true, active: active)
    let size = NSHostingView(rootView: view).fittingSize
    #expect(size.width == 28 && size.height == 28)
  }
}
