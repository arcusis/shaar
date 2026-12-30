// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Dispatch
import Foundation

extension BrowserEngine {
  func suspendInactiveTabs(now: Date = Date()) {
    guard !isClosed, let store else { return }
    let candidates = sleepingCandidates(in: store, liveOnly: true)
    freezeInactiveTabs(now: now, candidates: candidates)
    considerSleepingTabs(now: now, urgent: false, candidates: candidates)
  }

  func freezeInactiveTabs(now: Date = Date(), candidates: [SleepingTabScheduler.Candidate]? = nil) {
    guard !isClosed, let store else { return }
    sleepingTabs.freeze(
      candidates ?? sleepingCandidates(in: store, liveOnly: true), now: now,
      sleeping: store.sleepingTabIDs,
      evaluate: { [weak self] id, done in self?.evaluateFormSignal(id, done: done) ?? done(nil) },
      freeze: { [weak self] id, done in
        guard let self else {
          done(false)
          return
        }
        self.runtime.freezeTabID(id.uuidString, completion: done)
      },
      fresh: { [weak self] in
        guard let self, let store = self.store else { return [] }
        return self.sleepingCandidates(in: store, liveOnly: true)
      })
  }

  private func evaluateFormSignal(
    _ id: UUID, done: @escaping @MainActor (String?) -> Void
  ) {
    runtime.evaluate(inTabID: id.uuidString, script: SleepingFormSignal.script) { result in
      Self.deliverFormResult(result, to: done)
    }
  }

  func sleepForMemoryPressure(
    now: Date = Date(),
    pressure: SleepingTabScheduler.MemoryPressureLevel = .warning
  ) {
    considerSleepingTabs(now: now, urgent: true, pressure: pressure)
  }

  func startSleepingTabWatch() {
    let source = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: .main)
    source.setEventHandler { [weak self] in
      guard let self else { return }
      let event = self.memoryPressureSource?.data ?? []
      let pressure: SleepingTabScheduler.MemoryPressureLevel =
        event.contains(.critical) ? .critical : .warning
      self.sleepForMemoryPressure(pressure: pressure)
    }
    source.resume()
    memoryPressureSource = source
  }

  /// Runtime.evaluate replies off the main actor. A reply already on the main thread is delivered inline.
  private nonisolated static func deliverFormResult(
    _ result: String?, to done: @escaping @MainActor (String?) -> Void
  ) {
    let deliver: @MainActor @Sendable () -> Void = {
      done(result)
    }
    if Thread.isMainThread {
      MainActor.assumeIsolated(deliver)
    } else {
      DispatchQueue.main.async(execute: deliver)
    }
  }

  func wakeIfSleeping(_ id: UUID) {
    guard store?.sleepingTabIDs.contains(id) == true else { return }
    wakeNow(id)
  }

  private func wakeNow(_ id: UUID) {
    runtime.wakeTabID(id.uuidString) { [weak self] accepted in
      self?.store?.resolveWake(id, accepted: accepted)
    }
  }

  func acceptSleep(_ id: UUID) {
    guard let store, let tab = store.session.page(forTabID: id)?.tab,
      !wakeIfDebugging(tab)
    else { return }
    if store.session.selectedPage?.tab.id == id || store.visiblePageIDs.contains(id) {
      wakeNow(id)
      return
    }
    store.noteTabSleeping(id)
  }

  func wakeIfDebugging(_ tab: BrowserTab) -> Bool {
    guard debugging(tab.id).keepsAwake(tab) else { return false }
    wakeNow(tab.id)
    return true
  }

  private func debugging(_ id: UUID) -> SleepingTabScheduler.Debugging {
    let model = developerModels[id]
    #if !SHAAR_APPSTORE
      let agent = isUsedByAgent(id) || model?.agentBridge.isConnected == true
    #else
      let agent = false
    #endif
    return .init(
      inspector: inspectors[id] != nil,
      tools: runtime.devToolsView(forTabID: id.uuidString) != nil
        || model?.hasActiveSimulation == true || model?.performanceEnabled == true
        || model?.creatingBugReport == true,
      agent: agent,
      developmentModeEnabled: DevelopmentModePreference.isEnabled)
  }

  private func considerSleepingTabs(
    now: Date, urgent: Bool, candidates: [SleepingTabScheduler.Candidate]? = nil,
    pressure: SleepingTabScheduler.MemoryPressureLevel = .warning
  ) {
    guard !isClosed, let store else { return }
    sleepingTabs.consider(
      candidates ?? sleepingCandidates(in: store, liveOnly: true), now: now,
      sleeping: store.sleepingTabIDs,
      urgent: urgent, pressure: pressure,
      probe: { [weak self] id, done in
        guard let self else {
          done(false)
          return
        }
        self.runtime.probeTabLifecycle(forTabID: id.uuidString, completion: done)
      },
      evaluate: { [weak self] id, done in self?.evaluateFormSignal(id, done: done) ?? done(nil) },
      sleep: { [weak self] id, reason, done in
        guard let self else {
          done(false)
          return
        }
        self.runtime.sleepTabID(id.uuidString, reason: reason, completion: done)
      },
      fresh: { [weak self] in
        guard let self, let store = self.store else { return [] }
        return self.sleepingCandidates(in: store, liveOnly: true)
      },
      onSlept: { [weak self] id in self?.acceptSleep(id) })
  }

  func sleepingCandidates(
    in store: BrowserStore, liveOnly: Bool = false
  ) -> [SleepingTabScheduler.Candidate] {
    if liveOnly && liveTabs.isEmpty { return [] }
    let session = store.session
    var profileByTabID: [UUID: UUID] = [:]
    if liveOnly {
      profileByTabID.reserveCapacity(liveTabs.count)
    }
    for space in session.spaces {
      for tab in space.tabs {
        if liveOnly && !liveTabs.contains(tab.id) { continue }
        profileByTabID[tab.id] = space.profileID
      }
    }
    if !session.favoritePages.isEmpty {
      let favoriteProfiles = Dictionary(
        uniqueKeysWithValues: session.favorites.map { ($0.id, $0.profileID) })
      for page in session.favoritePages {
        if liveOnly && !liveTabs.contains(page.tab.id) { continue }
        if let profileID = favoriteProfiles[page.favoriteID] {
          profileByTabID[page.tab.id] = profileID
        }
      }
    }
    var downloadingByProfile: [UUID: Bool] = [:]
    return SleepingTabScheduler.candidates(
      in: store, liveTabs: liveTabs,
      isPlaying: { store.media.sessions[$0]?.isPlaying == true },
      isCapturing: { self.mediaAccess[$0]?.isCapturing == true },
      debugging: debugging,
      profileIsDownloading: { id in
        guard let profileID = profileByTabID[id] else { return false }
        if let cached = downloadingByProfile[profileID] { return cached }
        let isDownloading = self.downloads.hasActiveDownload(in: profileID)
        downloadingByProfile[profileID] = isDownloading
        return isDownloading
      },
      liveOnly: liveOnly)
  }
}
