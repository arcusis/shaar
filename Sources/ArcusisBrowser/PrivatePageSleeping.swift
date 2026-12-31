// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import BrowserCore
import Dispatch
import Foundation

extension PrivatePageSession {
  func suspendInactiveTabs(now: Date = Date()) {
    considerSleepingTabs(now: now, urgent: false)
  }

  func sleepForMemoryPressure(now: Date = Date()) {
    considerSleepingTabs(now: now, urgent: true)
  }

  /// Tests shorten the interval so the watch runs on every test run.
  func startSleepingTabWatch(every interval: Duration = .seconds(30)) {
    stopSleepingTabWatch()
    suspensionTask = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: interval, tolerance: interval / 10) } catch { return }
        guard let self, !self.isClosed else { return }
        self.suspendInactiveTabs()
      }
    }
    let source = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: .main)
    source.setEventHandler { [weak self] in
      self?.sleepForMemoryPressure()
    }
    source.resume()
    memoryPressureSource = source
  }

  func stopSleepingTabWatch() {
    suspensionTask?.cancel()
    suspensionTask = nil
    memoryPressureSource?.cancel()
    memoryPressureSource = nil
  }

  func wakeIfSleeping(_ id: UUID) {
    guard store?.sleepingTabIDs.contains(id) == true else { return }
    wakeNow(id)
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

  private func wakeNow(_ id: UUID) {
    runtime.wakePrivateTabID(
      id.uuidString, windowID: windowID, contextID: contextID
    ) { [weak self] accepted in
      self?.store?.resolveWake(id, accepted: accepted)
    }
  }

  func applyLifecycle(_ id: UUID, state: String, audible: Bool, capturing: Bool) {
    guard let store else { return }
    sleepingTabs.apply(
      state: state, audible: audible, capturing: capturing, id: id, store: store,
      wakeIfDebugging: wakeIfDebugging)
    #if !SHAAR_APPSTORE
      if let ducker = ZermLinkControl.shared.ducker, ducker.isDuckingActive {
        ducker.noteTabAudioStateChanged(duckableTabSnapshot(for: id))
      }
    #endif
  }

  private func wakeIfDebugging(_ tab: BrowserTab) -> Bool {
    guard debugging(tab.id).keepsAwake(tab) else { return false }
    wakeNow(tab.id)
    return true
  }

  private func debugging(_ id: UUID) -> SleepingTabScheduler.Debugging {
    .init(
      inspector: inspectors[id] != nil, tools: privateDeveloperTools.contains(id), agent: false,
      developmentModeEnabled: DevelopmentModePreference.isEnabled)
  }

  /// The downloads of the ordinary windows are not known here, and do not matter.
  private func considerSleepingTabs(now: Date, urgent: Bool) {
    guard !isClosed else { return }
    runtime.countDownloads(inPrivateContextID: contextID) { [weak self] running in
      self?.isDownloading = running > 0
      self?.requestSleep(now: now, urgent: urgent)
    }
  }

  private func requestSleep(now: Date, urgent: Bool) {
    guard !isClosed, let store else { return }
    sleepingTabs.consider(
      sleepingCandidates(in: store), now: now, sleeping: store.sleepingTabIDs, urgent: urgent,
      probe: { [weak self] id, done in
        guard let self else {
          done(false)
          return
        }
        self.runtime.probePrivateTabLifecycle(
          forTabID: id.uuidString, windowID: self.windowID, contextID: self.contextID,
          completion: done)
      },
      evaluate: { [weak self] id, done in
        guard let self else {
          done(nil)
          return
        }
        self.runtime.evaluate(
          inPrivateTabID: id.uuidString, windowID: self.windowID, contextID: self.contextID,
          script: SleepingFormSignal.script, completion: done)
      },
      sleep: { [weak self] id, reason, done in
        guard let self else {
          done(false)
          return
        }
        self.runtime.sleepPrivateTabID(
          id.uuidString, windowID: self.windowID, contextID: self.contextID, reason: reason,
          completion: done)
      },
      fresh: { [weak self] in
        guard let self, let store = self.store else { return [] }
        return self.sleepingCandidates(in: store)
      },
      onSlept: { [weak self] id in self?.acceptSleep(id) })
  }

  func sleepingCandidates(in store: BrowserStore) -> [SleepingTabScheduler.Candidate] {
    return SleepingTabScheduler.candidates(
      in: store, liveTabs: liveTabs,
      isPlaying: { store.media.sessions[$0]?.isPlaying == true },
      isCapturing: { self.mediaAccess[$0]?.isCapturing == true },
      debugging: debugging,
      profileIsDownloading: { _ in self.isDownloading })
  }
}
