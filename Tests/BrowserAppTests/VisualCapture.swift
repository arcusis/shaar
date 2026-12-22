// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Foundation
import SwiftUI

/// Render hosted views at a fixed 1x scale so pixel dimensions stay stable across displays.
enum VisualCapture {
  static let scale: CGFloat = 1

  @MainActor
  static func render(
    _ host: NSView, to url: URL, options: Data.WritingOptions = .atomic
  ) throws -> NSBitmapImageRep {
    let bitmap = try bitmap(of: host)
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
      throw VisualCaptureError.encoding
    }
    try data.write(to: url, options: options)
    return bitmap
  }

  /// Draws the view into memory. An ordinary display has a scale of 1, a Retina display one of 2.
  @MainActor
  static func bitmap(of host: NSView, scale: CGFloat = scale) throws -> NSBitmapImageRep {
    let bounds = host.bounds
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int((bounds.width * scale).rounded()),
        pixelsHigh: Int((bounds.height * scale).rounded()),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
      )
    else {
      throw VisualCaptureError.bitmapCreation
    }
    bitmap.size = bounds.size
    host.cacheDisplay(in: bounds, to: bitmap)
    return bitmap
  }

  /// Lays the view out in a window that is never ordered on screen, then renders it.
  @MainActor
  @discardableResult
  static func renderOffscreen<V: View>(
    _ view: V, size: NSSize, appearance: NSAppearance.Name, to url: URL
  ) throws -> NSBitmapImageRep {
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearance)
    defer { window.close() }
    let host = NSHostingView(rootView: view)
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    host.layoutSubtreeIfNeeded()
    return try render(host, to: url)
  }

  /// Renders into a temporary PNG and returns the bytes. The window stays offscreen.
  @MainActor
  static func pngOffscreen<V: View>(_ view: V, size: NSSize) throws -> Data {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "shaar-offscreen-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    _ = try renderOffscreen(view, size: size, appearance: .aqua, to: url)
    return try Data(contentsOf: url)
  }
}

/// A production-styled browser window that is never ordered on screen: titled, transparent
/// full-size titlebar, hidden title. Captures include the traffic lights from the frame view.
@MainActor
struct TitledWindowCapture {
  let window: NSWindow
  let host: NSView

  init<V: View>(_ view: V, size: NSSize, appearance: NSAppearance.Name = .aqua) {
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.appearance = NSAppearance(named: appearance)
    host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
  }

  var titlebarHeight: CGFloat { window.frame.height - window.contentLayoutRect.height }

  /// Renders the window frame view, including the traffic lights, at 2x.
  func render(to url: URL) throws -> NSBitmapImageRep {
    for _ in 0..<3 {
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    let frame = window.contentView?.superview ?? host
    let bounds = frame.bounds
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2),
        pixelsHigh: Int(bounds.height * 2),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { throw VisualCaptureError.bitmapCreation }
    bitmap.size = bounds.size
    frame.cacheDisplay(in: bounds, to: bitmap)
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
      throw VisualCaptureError.encoding
    }
    try data.write(to: url, options: .atomic)
    return bitmap
  }

  func close() {
    window.contentView = nil
    window.close()
  }
}

/// Vertical extent, in points from the window's top edge, of the plain page background in one
/// column of a 2x capture. The page card's content area is the only white run in that column.
struct PageContentExtent: Equatable {
  let top: CGFloat
  let bottom: CGFloat
  var height: CGFloat { bottom - top }

  init?(in bitmap: NSBitmapImageRep, column x: CGFloat, startingAt y: CGFloat) {
    let px = Int(x * 2)
    func isPage(_ row: Int) -> Bool {
      guard let color = bitmap.colorAt(x: px, y: row)?.usingColorSpace(.deviceRGB) else {
        return false
      }
      return min(color.redComponent, color.greenComponent, color.blueComponent) > 0.99
    }
    var upper = Int(y * 2)
    guard isPage(upper) else { return nil }
    while upper > 0, isPage(upper - 1) { upper -= 1 }
    var lower = Int(y * 2)
    while lower + 1 < bitmap.pixelsHigh, isPage(lower + 1) { lower += 1 }
    top = CGFloat(upper) / 2
    bottom = CGFloat(lower + 1) / 2
  }
}

enum VisualCaptureError: Error {
  case bitmapCreation
  case encoding
}
