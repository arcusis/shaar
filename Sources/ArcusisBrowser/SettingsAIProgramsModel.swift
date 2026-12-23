// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Observation
  import ShaarAgentProtocol

  /// The AI programs on this Mac, and the button that connects each with Shaar.
  @MainActor @Observable
  final class SettingsAIProgramsModel {
    struct Row: Identifiable, Equatable {
      let program: AIProgram
      let isConnected: Bool
      var id: String { program.rawValue }
    }

    struct Failure: Equatable {
      let program: AIProgram
      let reason: AISetup.Failure?
      /// Does the same in a terminal, where more programs are found. With the whole path of the tool,
      /// because the command `shaar` need not be installed.
      let command: String
    }

    typealias Apply = @Sendable ([AISetupStep]) async throws -> Void

    private(set) var rows: [Row] = []
    /// The program whose own command runs now. It can take some seconds.
    private(set) var busy: AIProgram?
    private(set) var connected: AIProgram?
    private(set) var failure: Failure?

    private let tool: String
    private let places: AIProgramPlaces
    private let apply: Apply

    init(tool: String, places: AIProgramPlaces = AIProgramPlaces(), apply: Apply? = nil) {
      self.tool = tool
      self.places = places
      self.apply = apply ?? { try await Self.applyInBackground($0, places) }
      refresh()
    }

    /// Only looks. Settings calls this when the page opens.
    func refresh() {
      rows = AIProgram.allCases.filter(places.isInstalled).map {
        Row(program: $0, isConnected: places.isConnected($0))
      }
    }

    func connect(_ program: AIProgram) async {
      let steps = places.connect(program, tool: tool, asks: false)
      if await change(program, steps, command: setup(program)) {
        connected = program
      }
    }

    func disconnect(_ program: AIProgram) async {
      await change(
        program, places.disconnect(program), command: setup(program) + " --remove")
    }

    private func setup(_ program: AIProgram) -> String { "\"\(tool)\" setup \(program.rawValue)" }

    @discardableResult
    private func change(
      _ program: AIProgram, _ steps: [AISetupStep], command: String
    ) async -> Bool {
      guard busy == nil else { return false }
      (busy, connected, failure) = (program, nil, nil)
      defer {
        busy = nil
        refresh()
      }
      do {
        try await apply(steps)
        return true
      } catch {
        failure = Failure(
          program: program, reason: error as? AISetup.Failure, command: command)
        return false
      }
    }

    @concurrent
    private static func applyInBackground(
      _ steps: [AISetupStep], _ places: AIProgramPlaces
    ) async throws {
      try AISetup(places: places, pathOfShell: AISetupProcess.pathOfShell).apply(steps)
    }
  }
#endif
