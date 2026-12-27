// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import IOKit.ps

/// Per-window soft budgets. Chromium has the final say on whether a tab can be discarded.
struct HardwarePerformanceProfile: Equatable, Sendable {
  enum Tier: Sendable { case constrained, balanced, workstation }

  let tier: Tier
  let liveTabLimit: Int
  let cachedPageLimit: Int
  let freezeTimeout: TimeInterval
  let discardTimeout: TimeInterval

  init(
    physicalMemory: UInt64, activeProcessorCount: Int, thermalState: ProcessInfo.ThermalState,
    isLowPowerModeEnabled: Bool, onBattery: Bool
  ) {
    let gib = Int(physicalMemory >> 30)
    let limit: Int
    let freeze: TimeInterval
    let discard: TimeInterval
    if gib <= 8 || isLowPowerModeEnabled || thermalState == .serious || thermalState == .critical {
      tier = .constrained
      limit = 8
      freeze = 2 * 60
      discard = 20 * 60
    } else if gib < 32 {
      tier = .balanced
      limit = 24
      freeze = SleepingTabsPolicy.defaultFreezeTimeout
      discard = SleepingTabsPolicy.defaultTimeout
    } else {
      tier = .workstation
      // Bound the pool by both RAM and available CPUs, including high-memory Ultra machines.
      limit = min(gib * 2, max(48, activeProcessorCount * 16), 512)
      freeze = 10 * 60
      discard = 4 * 60 * 60
    }
    liveTabLimit = onBattery ? limit * 3 / 4 : limit
    cachedPageLimit = max(3, liveTabLimit / 2)
    freezeTimeout = onBattery ? freeze / 2 : freeze
    discardTimeout = onBattery ? discard / 2 : discard
  }

  // Share a short-lived snapshot across windows and form callbacks. Avoid power-source IPC
  // during selection or resize. Each 30-second suspension sweep sees fresh power and thermals.
  @MainActor private static var sample: (time: ContinuousClock.Instant, profile: Self)?

  @MainActor static var current: Self {
    let now = ContinuousClock.now
    if let sample, now - sample.time < .seconds(15) { return sample.profile }
    let process = ProcessInfo.processInfo
    let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
    let source = info.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() }
    let profile = Self(
      physicalMemory: process.physicalMemory, activeProcessorCount: process.activeProcessorCount,
      thermalState: process.thermalState, isLowPowerModeEnabled: process.isLowPowerModeEnabled,
      onBattery: source as String? == kIOPSBatteryPowerValue)
    sample = (now, profile)
    return profile
  }
}

/// Screen capabilities belong to the window, including when the internal display is asleep.
struct DisplayProfile {
  let maximumFramesPerSecond: Int
  let backingScaleFactor: CGFloat
  let colorSpace: NSColorSpace?
  let potentialHeadroom: CGFloat

  init(
    maximumFramesPerSecond: Int, backingScaleFactor: CGFloat,
    colorSpace: NSColorSpace?, potentialHeadroom: CGFloat
  ) {
    self.maximumFramesPerSecond = maximumFramesPerSecond > 0 ? maximumFramesPerSecond : 60
    self.backingScaleFactor = backingScaleFactor > 0 ? backingScaleFactor : 1
    self.colorSpace = colorSpace
    self.potentialHeadroom = max(1, potentialHeadroom)
  }

  @MainActor init(screen: NSScreen) {
    self.init(
      maximumFramesPerSecond: screen.maximumFramesPerSecond,
      backingScaleFactor: screen.backingScaleFactor, colorSpace: screen.colorSpace,
      potentialHeadroom: screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
  }

  var frameRateRange: CAFrameRateRange {
    let rate = Float(maximumFramesPerSecond)
    return CAFrameRateRange(minimum: min(60, rate), maximum: rate, preferred: rate)
  }

  @MainActor func apply(to layer: CALayer) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    layer.contentsScale = backingScaleFactor
    layer.preferredDynamicRange = potentialHeadroom > 1 ? .high : .standard
    // Only the shell background is ours. Chromium owns the color tags on its video surfaces.
    let background = NSColor.windowBackgroundColor
    layer.backgroundColor =
      (colorSpace.flatMap { background.usingColorSpace($0) } ?? background).cgColor
  }
}
