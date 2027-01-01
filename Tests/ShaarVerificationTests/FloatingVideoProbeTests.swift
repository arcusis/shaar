// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Testing

@testable import ArcusisBrowser
@testable import ShaarVerification

@MainActor
struct FloatingVideoProbeTests {
  typealias Probe = FloatingVideoProbe

  @Test func dragStartsAtTheKnobAndEndsAtTheTrackMidpoint() {
    let bounds = CGRect(x: 0, y: 0, width: 220, height: 24)
    for (time, center) in [(0.0, 10.0), (15.0, 60.0), (60.0, 210.0)] {
      let drag = Probe.drag(bounds: bounds, knob: 20, position: time, duration: 60)
      #expect(drag.start == CGPoint(x: center, y: 12))
      #expect(drag.end == CGPoint(x: 110, y: 12))
    }
  }

  @Test func pointerCoordinatesAreRelativeToThePanelOnAnotherDisplay() {
    let frame = CGRect(x: -900, y: 250, width: 440, height: 248)
    let point = Probe.panelPoint(CGPoint(x: -680, y: 280), frame: frame)
    #expect(point == CGPoint(x: 220, y: 30))
  }

  @Test func callRequiresEveryRegisteredButtonAndBothDeviceStates() {
    let all: Set<PictureInPictureControlsView.Control> = [
      .previous, .next, .microphone, .camera, .hangUp,
    ]
    #expect(Probe.ready(all.union([.close]), microphone: false, camera: true))
    for missing in all {
      #expect(!Probe.ready(all.subtracting([missing]), microphone: false, camera: true))
    }
    for wrong: Bool? in [nil, true] {
      #expect(!Probe.ready(all, microphone: wrong, camera: true))
    }
    for wrong: Bool? in [nil, false] {
      #expect(!Probe.ready(all, microphone: false, camera: wrong))
    }
    #expect(
      Probe.handlers.map { $0.1 } == [
        "previoustrack", "nexttrack", "togglemicrophone", "togglecamera", "hangup",
      ])
    #expect(
      Probe.handlerNames == "'previoustrack','nexttrack','togglemicrophone','togglecamera','hangup'"
    )
    for (control, handler) in Probe.handlers {
      #expect(control.action?.rawValue == handler)
    }
  }

  @Test func onlyLatestHandlerCounts() {
    #expect(Probe.received("nexttrack", in: ["log": ["previoustrack", "nexttrack"]]))
    #expect(!Probe.received("nexttrack", in: ["log": ["nexttrack", "hangup"]]))
    #expect(!Probe.received("nexttrack", in: ["log": "nexttrack"]))
    #expect(!Probe.received("nexttrack", in: nil))
  }

  @Test func playbackAndSeekHaveDifferentStrictThresholds() {
    #expect(!Probe.advanced(from: 0, to: 0.2))
    #expect(Probe.advanced(from: 0, to: 0.21))
    #expect(!Probe.advanced(from: 2, to: 1))
    #expect(Probe.atPosition(["time": 29.51], near: 30))
    #expect(Probe.atPosition(["time": 30.49], near: 30))
    #expect(!Probe.atPosition(["time": 30.5], near: 30))
    #expect(!Probe.atPosition(["time": 29.5], near: 30))
    #expect(!Probe.atPosition(["time": "30"], near: 30))
    #expect(!Probe.atPosition(nil, near: 0))
  }

  @Test func hiddenPanelMustAlsoIgnoreMouseEvents() {
    #expect(Probe.canDrive(alpha: 0, ignoresMouse: true))
    #expect(!Probe.canDrive(alpha: 0.01, ignoresMouse: true))
    #expect(!Probe.canDrive(alpha: 0, ignoresMouse: false))
  }
}
