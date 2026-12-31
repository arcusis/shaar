// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

@testable import ArcusisBrowser

/// Expectations for the loopback player's controls and Media Session reports.
@MainActor
enum FloatingVideoProbe {
  typealias Control = PictureInPictureControlsView.Control

  static let handlers: [(Control, String)] = [
    (.previous, "previoustrack"),
    (.next, "nexttrack"),
    (.microphone, "togglemicrophone"),
    (.camera, "togglecamera"),
    (.hangUp, "hangup"),
  ]

  static var handlerNames: String {
    handlers.map { "'\($0.1)'" }.joined(separator: ",")
  }

  static func canDrive(alpha: CGFloat, ignoresMouse: Bool) -> Bool {
    alpha == 0 && ignoresMouse
  }

  static func ready(_ controls: Set<Control>, microphone: Bool?, camera: Bool?) -> Bool {
    guard microphone == false, camera == true else { return false }
    return handlers.allSatisfy { controls.contains($0.0) }
  }

  static func received(_ name: String, in report: [String: Any]?) -> Bool {
    let log = report?["log"] as? [String]
    return log?.last == name
  }

  static func advanced(from start: Double, to current: Double) -> Bool {
    current > start + 0.2
  }

  static func position(in report: [String: Any]?) -> Double? {
    report?["time"] as? Double
  }

  static func atPosition(_ report: [String: Any]?, near expected: Double) -> Bool {
    guard let time = position(in: report) else { return false }
    return abs(time - expected) < 0.5
  }

  static func panelPoint(_ screenPoint: CGPoint, frame: CGRect) -> CGPoint {
    CGPoint(x: screenPoint.x - frame.minX, y: screenPoint.y - frame.minY)
  }

  /// The knob travels between its two end centers, not the edges of the slider.
  static func drag(bounds: CGRect, knob: CGFloat, position: Double, duration: Double)
    -> (start: CGPoint, end: CGPoint)
  {
    let fraction = position / duration
    let width = bounds.width - knob
    let start = CGPoint(x: knob / 2 + width * fraction, y: bounds.midY)
    let end = CGPoint(x: bounds.midX, y: bounds.midY)
    return (start, end)
  }
}
