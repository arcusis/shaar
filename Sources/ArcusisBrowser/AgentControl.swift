// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import BrowserCore
  import Foundation
  import Observation
  import ShaarAgentProtocol
  import os

  /// The one switch of AI control. While it is on, every program of this user can work in the
  /// ordinary profiles and tabs through the tool `shaar`.
  @MainActor
  @Observable
  final class AgentControl {
    static let shared = AgentControl(
      path: AgentSocket.path(isPreview: ProductIdentity.isEnginePreviewBundle))

    /// Set by the switch in Settings and remembered.
    var isOn: Bool {
      didSet {
        defaults.set(isOn, forKey: AgentStart.setting)
        update()
      }
    }

    /// Off although the switch is on: another copy of Shaar already answers, or the place for the
    /// connection could not be made.
    private(set) var isListening = false

    @ObservationIgnored private let path: String?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let inUse: AgentTabUse
    @ObservationIgnored private var service: AgentService?
    @ObservationIgnored private var server: AgentServer?
    @ObservationIgnored private var isQuitting = false

    init(path: String?, defaults: UserDefaults = .standard, inUse: AgentTabUse = .shared) {
      self.path = path
      self.defaults = defaults
      self.inUse = inUse
      isOn = defaults.bool(forKey: AgentStart.setting)
    }

    /// Called once the windows of Shaar are there.
    func start(_ service: AgentService) {
      self.service = service
      isQuitting = false
      for note in [AgentStart.quit, AgentStart.update] { defaults.removeObject(forKey: note) }
      update()
    }

    /// Called when Shaar quits. The next command of an agent would open it again at once, so the
    /// tool finds a note if the user quit it during the work of an agent, or if an update comes.
    func end(updating: Bool = false, restarting: Bool = false) {
      if updating {
        defaults.set(Date.now, forKey: AgentStart.update)
      } else if !restarting, !inUse.names.isEmpty {
        defaults.set(Date.now, forKey: AgentStart.quit)
      }
      isQuitting = true
      update()
    }

    private func stopListening() {
      guard let server else { return }
      let reason: AgentError = isQuitting ? .isClosing : .isSwitchedOff
      server.stop(because: reason)
      self.server = nil
      isListening = false
      inUse.endAll(for: reason)
    }

    private func update() {
      guard isOn, !isQuitting, let service, let path else {
        stopListening()
        service?.stop()
        return
      }
      guard server == nil else { return }
      server = AgentServer(path: path) { await service.answer($0) }
      isListening = server != nil
      if !isListening {
        Logger(subsystem: "com.arcusis.browser", category: "ai-control")
          .error("AI control could not start to listen.")
      }
    }
  }
#endif
