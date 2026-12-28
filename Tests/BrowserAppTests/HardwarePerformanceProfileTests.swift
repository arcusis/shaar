// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct HardwarePerformanceProfileTests {
  private func mac(
    _ gib: UInt64, cores: Int = 10, battery: Bool = false, lowPower: Bool = false,
    thermal: ProcessInfo.ThermalState = .nominal
  ) -> HardwarePerformanceProfile {
    HardwarePerformanceProfile(
      physicalMemory: gib << 30, activeProcessorCount: cores, thermalState: thermal,
      isLowPowerModeEnabled: lowPower, onBattery: battery)
  }

  @Test func airAndDesktopBudgetsFollowAvailablePower() {
    let air = mac(8, cores: 8, battery: true)
    #expect(air.tier == .constrained)
    #expect(air.liveTabLimit == 6)
    #expect(air.freezeTimeout == 60)
    #expect(air.discardTimeout == 600)
    #expect(air.cachedPageLimit < mac(8).cachedPageLimit)
    let unplugged = mac(16, battery: true)
    let mini = mac(24)
    #expect(unplugged.tier == .balanced)
    #expect(unplugged.freezeTimeout < mac(16).freezeTimeout)
    #expect(unplugged.liveTabLimit < mac(16).liveTabLimit)
    #expect(unplugged.discardTimeout < mac(16).discardTimeout)
    #expect(mini.tier == .balanced)
    #expect(mini.discardTimeout == SleepingTabsPolicy.defaultTimeout)
    #expect(mini.freezeTimeout == SleepingTabsPolicy.defaultFreezeTimeout)
    #expect(mac(12).tier == .balanced)
    #expect(mac(32).tier == .workstation)
  }

  @Test func proMaxAndUltraScaleWithMemoryAndActiveCores() {
    let machines = [
      mac(36, cores: 12), mac(64, cores: 16), mac(128, cores: 16),
      mac(192, cores: 24), mac(512, cores: 32),
    ]
    for machine in machines {
      #expect(machine.tier == .workstation)
      #expect(machine.discardTimeout > mac(24).discardTimeout)
      #expect(machine.freezeTimeout > mac(24).freezeTimeout)
    }
    for (small, large) in zip(machines, machines.dropFirst()) {
      #expect(small.liveTabLimit < large.liveTabLimit)
      #expect(small.cachedPageLimit < large.cachedPageLimit)
    }
    #expect(mac(512, cores: 16).liveTabLimit < mac(512, cores: 32).liveTabLimit)
    #expect(mac(512, cores: 64).liveTabLimit == 512)
    #expect(HardwarePerformanceProfile.current.liveTabLimit > 0)
  }

  @Test func powerAndThermalOverridesWinEvenOnUltra() {
    #expect(mac(512, lowPower: true).tier == .constrained)
    #expect(mac(128, thermal: .serious).tier == .constrained)
    #expect(mac(512, thermal: .critical).tier == .constrained)
    #expect(mac(64, thermal: .fair).tier == .workstation)
  }

  @Test func switchingFromXDRToAnExternalMonitorClearsScaleAndHeadroom() {
    let layer = CALayer()
    // ProMotion XDR, Studio Display, Pro Display XDR, standard-density external display.
    for (fps, scale, headroom, color) in [
      (120, CGFloat(2), CGFloat(8), NSColorSpace.displayP3),
      (60, 2, 1, .displayP3), (60, 2, 10, .displayP3), (60, 1, 1, .sRGB),
    ] {
      let screen = DisplayProfile(
        maximumFramesPerSecond: fps, backingScaleFactor: scale, colorSpace: color,
        potentialHeadroom: headroom)
      #expect(screen.frameRateRange.maximum == Float(fps))
      #expect(screen.frameRateRange.preferred == Float(fps))
      #expect(screen.frameRateRange.minimum == 60)
      #expect(screen.colorSpace == color)
      #expect(screen.potentialHeadroom == headroom)
      screen.apply(to: layer)
      #expect(layer.contentsScale == scale)
      #expect(layer.preferredDynamicRange == (headroom > 1 ? .high : .standard))
      #expect(layer.backgroundColor?.colorSpace == color.cgColorSpace)
    }
    let unknown = DisplayProfile(
      maximumFramesPerSecond: 0, backingScaleFactor: 0, colorSpace: nil, potentialHeadroom: 0)
    #expect(unknown.frameRateRange.maximum == 60)
    #expect(unknown.backingScaleFactor == 1)
    #expect(unknown.potentialHeadroom == 1)
    unknown.apply(to: layer)
    #expect(layer.backgroundColor != nil)
    for screen in NSScreen.screens {
      let profile = DisplayProfile(screen: screen)
      #expect(profile.backingScaleFactor == screen.backingScaleFactor)
      #expect(profile.colorSpace == screen.colorSpace)
    }
  }

  @Test func budgetTrimsOnlyOldEligibleTabsAndHonorsUserTimeout() {
    let scheduler = SleepingTabScheduler()
    scheduler.capability = .capable
    scheduler.policy = { SleepingTabsPolicy() }
    scheduler.hardware = { mac(8, battery: true) }
    scheduler.automaticTimeout = { true }
    var tabs = (0..<9).map { _ in
      SleepingTabScheduler.Candidate(
        id: UUID(), host: "example.org", isPinned: false, keepAlive: false, isVisible: false,
        isPrivateActive: false, isPlaying: false, isCapturing: false, hasInspector: false,
        hasDeveloperTools: false, hasAgentConnection: false, profileIsDownloading: false,
        isLive: true)
    }
    tabs[0].isVisible = true
    tabs[1].isPinned = true
    tabs[2].isPlaying = true
    let start = Date()
    var discarded: [UUID] = []
    func sweep(_ seconds: TimeInterval) {
      let candidates = tabs
      scheduler.consider(
        candidates, now: start.addingTimeInterval(seconds), sleeping: [tabs[3].id], urgent: false,
        probe: { _, done in done(true) },
        evaluate: { _, done in done(#"{"edited":false}"#) },
        sleep: { _, _, done in done(true) }, fresh: { candidates },
        onSlept: { discarded.append($0) })
    }
    #expect(scheduler.freezableCandidates(tabs, now: start, sleeping: []).isEmpty)
    sweep(0)
    sweep(59)
    #expect(discarded.isEmpty)
    #expect(
      scheduler.freezableCandidates(tabs, now: start.addingTimeInterval(60), sleeping: []).count
        == 6)
    scheduler.automaticTimeout = { false }
    sweep(61)
    #expect(discarded.isEmpty)
    scheduler.automaticTimeout = { true }
    scheduler.hardware = { mac(128) }
    sweep(62)
    #expect(discarded.isEmpty)
    scheduler.hardware = { mac(8, battery: true) }
    sweep(63)
    #expect(discarded == [tabs[4].id, tabs[5].id])
    sweep(600)
    #expect(discarded.suffix(3) == tabs.suffix(3).map(\.id))
  }
}
