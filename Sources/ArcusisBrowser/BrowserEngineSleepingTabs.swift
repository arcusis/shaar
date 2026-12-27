// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Dispatch
import Foundation

extension BrowserEngine {
  func suspendInactiveTabs(now: Date = Date()) {
    freezeInactiveTabs(now: now)
    considerSleepingTabs(now: now, urgent: false)
  }

  func freezeInactiveTabs(now: Date = Date()) {
    guard !isClosed, let store else { return }
    sleepingTabs.freeze(
      sleepingCandidates(in: store), now: now, sleeping: store.sleepingTabIDs,
      evaluate: { [weak self] id, done in self?.evaluateFormSignal(id, done: done) ?? done(nil) },
      freeze: { [weak self] id in self?.runtime.freezeTabID(id.uuidString) { _ in } },
      fresh: { [weak self] in
        guard let self, let store = self.store else { return [] }
        return self.sleepingCandidates(in: store)
      })
  }

  private func evaluateFormSignal(
    _ id: UUID, done: @escaping @MainActor (String?) -> Void
  ) {
    runtime.evaluate(inTabID: id.uuidString, script: SleepingFormSignal.script) { result in
      Self.deliverFormResult(result, to: done)
    }
  }

  func sleepForMemoryPressure(now: Date = Date()) {
    considerSleepingTabs(now: now, urgent: true)
  }

  func startSleepingTabWatch() {
    let source = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: .main)
    source.setEventHandler { [weak self] in
      self?.sleepForMemoryPressure()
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
      agent: agent)
  }

  private func considerSleepingTabs(now: Date, urgent: Bool) {
    guard !isClosed, let store else { return }
    sleepingTabs.consider(
      sleepingCandidates(in: store), now: now, sleeping: store.sleepingTabIDs, urgent: urgent,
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
        return self.sleepingCandidates(in: store)
      },
      onSlept: { [weak self] id in self?.acceptSleep(id) })
  }

  func sleepingCandidates(in store: BrowserStore) -> [SleepingTabScheduler.Candidate] {
    let session = store.session
    var profileByTabID: [UUID: UUID] = [:]
    for space in session.spaces {
      for tab in space.tabs { profileByTabID[tab.id] = space.profileID }
    }
    let favoriteProfiles = Dictionary(
      uniqueKeysWithValues: session.favorites.map { ($0.id, $0.profileID) })
    for page in session.favoritePages {
      if let profileID = favoriteProfiles[page.favoriteID] {
        profileByTabID[page.tab.id] = profileID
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
      })
  }
}
