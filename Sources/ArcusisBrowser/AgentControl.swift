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
    private static let key = "AIControlIsOn"

    /// Set by the switch in Settings and remembered.
    var isOn: Bool {
      didSet {
        defaults.set(isOn, forKey: Self.key)
        update()
        if isOn != oldValue { programs?.follow(isOn: isOn) }
      }
    }

    /// Off although the switch is on: another copy of Shaar already answers, or the place for the
    /// connection could not be made.
    private(set) var isListening = false

    /// The AI programs that the switch connects. None in a copy of Shaar that does not stay where it
    /// is.
    @ObservationIgnored private(set) var programs: AIProgramsModel?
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
      isOn = defaults.bool(forKey: Self.key)
    }

    /// Called once the windows of Shaar are there.
    func start(_ service: AgentService) {
      self.service = service
      isQuitting = false
      update()
    }

    /// Connects what is new now, and what `lookForPrograms` finds later.
    func connect(_ programs: AIProgramsModel) {
      self.programs = programs
      lookForPrograms()
    }

    /// Called whenever Shaar comes to the front, because a program may have been installed meanwhile.
    func lookForPrograms() {
      if isOn { programs?.lookForNew() }
    }

    /// Called when Shaar quits.
    func end() {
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
