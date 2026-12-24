// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import Foundation
  import Observation
  import ShaarAgentProtocol

  /// The AI programs on this Mac and the skill that tells them about Shaar. The switch of AI control
  /// connects them all, and Settings has a button for each.
  @MainActor @Observable
  final class AIProgramsModel {
    /// Made when it is needed for the first time, because it looks at files of other programs.
    static let shared = AIProgramsModel(tool: ShaarCommandInstaller().tool.path)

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
    /// What the last change did.
    private(set) var connected: [AIProgram] = []
    private(set) var failures: [Failure] = []
    /// Where the skill belongs, if it could not be put there or taken away.
    private(set) var refusedSkill: URL?

    private let tool: String
    private let places: AIProgramPlaces
    private let skill: AgentSkillFolder
    private let apply: Apply
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private(set) var lastChange: Task<Void, Never>?
    /// What did not work is tried once until the switch changes or Shaar starts again.
    @ObservationIgnored private var tried: Set<String> = []

    init(
      tool: String, places: AIProgramPlaces = AIProgramPlaces(), defaults: UserDefaults = .standard,
      apply: Apply? = nil
    ) {
      self.tool = tool
      self.places = places
      self.defaults = defaults
      self.apply = apply ?? { try await Self.applyInBackground($0, places) }
      skill = AgentSkillFolder(places: places, tool: tool)
      refresh()
    }

    /// The programs start the tool in this copy of Shaar, so it has to be there tomorrow as well.
    var staysInPlace: Bool {
      FileManager.default.isExecutableFile(atPath: tool) && !AppPlace.isPassing(URL(filePath: tool))
    }

    /// Only looks. Settings calls this when the page opens.
    func refresh() {
      rows = AIProgram.allCases.filter(places.isInstalled).map {
        Row(program: $0, isConnected: places.isConnected($0))
      }
    }

    // MARK: - The buttons

    func connect(_ program: AIProgram) async {
      await inTurn {
        self.forgetNews()
        await self.change(program, connects: true)
      }.value
    }

    func disconnect(_ program: AIProgram) async {
      await inTurn {
        self.forgetNews()
        await self.change(program, connects: false)
      }.value
    }

    // MARK: - The switch

    /// On connects every program that is new to Shaar. Off takes everything back.
    @discardableResult
    func follow(isOn: Bool) -> Task<Void, Never> {
      inTurn {
        self.tried = []
        self.forgetNews()
        await isOn ? self.connectNew() : self.disconnectAll()
      }
    }

    /// Looks for programs that were installed since. Called often while the switch is on.
    @discardableResult
    func lookForNew() -> Task<Void, Never>? {
      guard needsSkill || !newPrograms.isEmpty else { return nil }
      return inTurn { await self.connectNew() }
    }

    /// Without those that the switch has connected before: who disconnected one wants it so.
    private var newPrograms: [AIProgram] {
      AIProgram.allCases.filter { isNew($0.rawValue) && places.isInstalled($0) }
    }

    private var needsSkill: Bool {
      isNew(Self.skillName) || skill.isOutdated && !tried.contains(Self.skillName)
    }

    private func isNew(_ name: String) -> Bool {
      !settled.contains(name) && !tried.contains(name)
    }

    private func connectNew() async {
      if needsSkill { changeSkill(isInstalled: true) }
      for program in newPrograms {
        guard !places.isConnected(program) else {
          settled.insert(program.rawValue)
          continue
        }
        tried.insert(program.rawValue)
        await change(program, connects: true, isAsked: false)
      }
    }

    private func disconnectAll() async {
      for program in AIProgram.allCases where places.isConnected(program) {
        await change(program, connects: false)
        if !places.isConnected(program) { settled.remove(program.rawValue) }
      }
      if skill.isInstalled { changeSkill(isInstalled: false) }
    }

    private func changeSkill(isInstalled: Bool) {
      tried.insert(Self.skillName)
      do {
        try isInstalled ? skill.install() : skill.remove()
        if isInstalled { settled.insert(Self.skillName) } else { settled.remove(Self.skillName) }
      } catch {
        refusedSkill = skill.file
      }
    }

    /// The programs, and the skill, whose connection is the decision of the user from now on.
    private var settled: Set<String> {
      get { Set(defaults.stringArray(forKey: Self.settledKey) ?? []) }
      set { defaults.set(newValue.sorted(), forKey: Self.settledKey) }
    }

    private static let settledKey = "AIProgramsSettled"
    private static let skillName = "skill"

    // MARK: - One change

    /// One after the other, so that off right after on takes back what on has done.
    private func inTurn(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
      let task = Task { [lastChange] in
        await lastChange?.value
        await work()
      }
      lastChange = task
      return task
    }

    private func forgetNews() { (connected, failures, refusedSkill) = ([], [], nil) }

    /// - Parameter isAsked: whether the user wants this program. A folder can be left over from one
    ///   that is gone, and that is no news for somebody who did not ask.
    private func change(_ program: AIProgram, connects: Bool, isAsked: Bool = true) async {
      busy = program
      defer {
        busy = nil
        refresh()
      }
      do {
        try await apply(
          connects
            ? places.connect(program, tool: tool, asks: false) : places.disconnect(program))
        settled.insert(program.rawValue)
        if connects { connected.append(program) }
      } catch {
        let reason = error as? AISetup.Failure
        if case .programNotFound = reason, !isAsked { return }
        failures.append(
          Failure(program: program, reason: reason, command: command(program, connects: connects)))
      }
    }

    private func command(_ program: AIProgram, connects: Bool) -> String {
      "\"\(tool)\" setup \(program.rawValue)" + (connects ? "" : " --remove")
    }

    @concurrent
    private static func applyInBackground(
      _ steps: [AISetupStep], _ places: AIProgramPlaces
    ) async throws {
      try AISetup(places: places, pathOfShell: AISetupProcess.pathOfShell).apply(steps)
    }
  }
#endif
