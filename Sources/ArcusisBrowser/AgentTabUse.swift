// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if !SHAAR_APPSTORE
  import ChromiumBridge
  import Foundation
  import Observation
  import ShaarAgentProtocol

  /// The native page behind one turn. A new document or window gets a fresh session.
  @MainActor
  final class AgentPageSession {
    @TaskLocal static var current: AgentPageSession?

    let target: AgentEngineTarget
    let runtime: ARCChromiumRuntime
    let document: UUID?
    var lastWake: ContinuousClock.Instant?
    var lastFocus: ContinuousClock.Instant?
    var accessibilityDocument: String?

    init(target: AgentEngineTarget, runtime: ARCChromiumRuntime, document: UUID?) {
      self.target = target
      self.runtime = runtime
      self.document = document
    }
  }

  /// Which tabs agents work in, and what the pages there ask. The sidebar shows a sign on such a
  /// tab, it does not go to sleep, and the user can take it back.
  @MainActor
  @Observable
  final class AgentTabUse {
    static let shared = AgentTabUse()

    /// The name of the agent for every tab that one uses or used a short while ago. Empty if the
    /// agent did not say its name.
    private(set) var names: [UUID: String] = [:]
    var hasActiveAgentTabs: Bool { !names.isEmpty }
    /// Tabs the user took back.
    private(set) var stopped: Set<UUID> = []
    /// Tabs that an agent closes right now.
    @ObservationIgnored private(set) var closing: Set<UUID> = []
    /// Deadlines until which a tab's last input is attributed to an agent (6s after input ends).
    @ObservationIgnored private var agentInputUntil: [UUID: ContinuousClock.Instant] = [:]
    /// In-flight real input operations per tab.
    @ObservationIgnored private var activeAgentInputs: [UUID: Int] = [:]
    @ObservationIgnored var now: () -> ContinuousClock.Instant = { .now }
    @ObservationIgnored var agentInputWindow: Duration = .seconds(6)

    private struct Dialog {
      let request: JavaScriptDialogRequest
      var isShown: Bool
      let answer: (Bool, String?) -> Void

      var error: AgentError {
        let words = "\(request.kind.rawValue): \(request.message)"
        return AgentError(
          .dialogOpen, "\(words). Answer it with shaar dialog --tab \(request.tabID.uuidString).")
      }
    }

    /// What runs in a tab or waits for its turn there.
    private struct Work {
      let cancel: () -> Void
      var reason: AgentError?
    }

    @ObservationIgnored private var sessions: [UUID: AgentPageSession] = [:]

    func session(for place: AgentTabPlace) -> AgentPageSession {
      let id = place.tab.id
      let engine = place.context.engine
      let document = engine.pages[id]?.documentID
      if let session = sessions[id], session.target == place.target, session.document == document,
        session.runtime === engine.runtime, engine.hasPage(id), !place.hasCrashed,
        !place.context.store.sleepingTabIDs.contains(id)
      {
        return session
      }
      let session = AgentPageSession(
        target: place.target, runtime: engine.runtime, document: document)
      sessions[id] = session
      return session
    }

    /// What the page of each tab opened since the last answer about it.
    @ObservationIgnored private var opened: [UUID: [UUID]] = [:]
    /// Non-blocking page questions held out of the user's way, attached as notes on the next reply.
    @ObservationIgnored private var notes: [UUID: [String]] = [:]
    @ObservationIgnored private var dialogs: [UUID: Dialog] = [:]
    @ObservationIgnored private var work: [UUID: [UUID: Work]] = [:]
    @ObservationIgnored private let turns = AgentTurns<UUID>()
    @ObservationIgnored private var ends: [UUID: Task<Void, Never>] = [:]
    /// Told about a tab that the user takes back.
    @ObservationIgnored var onTakenBack: ((UUID) -> Void)?
    /// Told about a tab whose sign goes away.
    @ObservationIgnored var onForgotten: ((UUID) -> Void)?
    /// An agent thinks between two commands. The sign must not come and go.
    @ObservationIgnored private let lasting: Duration

    init(lasting: Duration = .seconds(120)) { self.lasting = lasting }

    /// Does one thing in a tab, after everything that came earlier. A dialog of the page or the
    /// user ends it, also while it waits.
    func run<Value: Sendable>(
      in tab: UUID, by agent: String?, _ thing: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
      try await count(in: tab, by: agent) { [self] in
        try await turns.run(tab) { [self] in
          try check(tab)
          mark(tab, by: agent)
          return try await thing()
        }
      }
    }

    /// Does the same without waiting for a turn, and keeps nobody else waiting.
    func watch<Value: Sendable>(
      in tab: UUID, by agent: String?, _ thing: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
      try await count(in: tab, by: agent) { [self] in
        // The user may have been faster.
        try Task.checkCancellation()
        mark(tab, by: agent)
        return try await thing()
      }
    }

    /// Knows of the work until it is done, so that the sign stays and the user can end it.
    private func count<Value: Sendable>(
      in tab: UUID, by agent: String?, _ thing: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
      try check(tab)
      let id = UUID()
      let task = Task { try await thing() }
      work[tab, default: [:]][id] = Work { task.cancel() }
      defer {
        work[tab]?[id] = nil
        if work[tab]?.isEmpty == true { work[tab] = nil }
        // Without a name the user ended this.
        if names[tab] != nil { mark(tab, by: agent) }
      }
      let result = await withTaskCancellationHandler {
        await task.result
      } onCancel: {
        task.cancel()
      }
      // The work may be done in the same moment, such as a wait whose recording ends with it.
      if let reason = work[tab]?[id]?.reason { throw reason }
      return try result.get()
    }

    /// Knows during the work that an agent closes these tabs and not the user.
    func whileClosing(_ tabs: [UUID], _ work: () async throws -> Void) async rethrows {
      closing.formUnion(tabs)
      defer { closing.subtract(tabs) }
      try await work()
    }

    /// Fails if nothing can be done in the tab now.
    func check(_ tab: UUID) throws {
      try checkNotStopped(tab)
      if let dialog = dialogs[tab] { throw dialog.error }
    }

    func checkNotStopped(_ tab: UUID) throws {
      if stopped.contains(tab) { throw Self.takenBack }
    }

    func recordAgentInput(in tab: UUID) {
      agentInputUntil[tab] = now().advanced(by: agentInputWindow)
      ARCShaarActivationGuard()?.recordAgentInput()
    }

    func withAgentInput<Value>(
      in tab: UUID, _ body: () async throws -> Value
    ) async rethrows -> Value {
      activeAgentInputs[tab, default: 0] += 1
      recordAgentInput(in: tab)
      defer {
        let remaining = (activeAgentInputs[tab] ?? 1) - 1
        if remaining > 0 {
          activeAgentInputs[tab] = remaining
        } else {
          activeAgentInputs[tab] = nil
        }
        if agentInputUntil[tab] != nil { recordAgentInput(in: tab) }
      }
      return try await body()
    }

    func recordPersonInput(in tabs: Set<UUID>) {
      for tab in tabs {
        agentInputUntil[tab] = nil
        activeAgentInputs[tab] = nil
      }
      ARCShaarActivationGuard()?.clearAgentInput()
    }

    func recordPersonInput(in tab: UUID?) {
      recordPersonInput(in: tab.map { [$0] } ?? [])
    }

    func isLastInputByAgent(_ tab: UUID) -> Bool {
      if (activeAgentInputs[tab] ?? 0) > 0 { return true }
      guard let deadline = agentInputUntil[tab] else { return false }
      if now() < deadline { return true }
      agentInputUntil[tab] = nil
      return false
    }

    func mark(_ tab: UUID, by agent: String?) {
      let name = agent.map { String($0.prefix(40)) } ?? names[tab] ?? ""
      if names[tab] != name { names[tab] = name }
      ARCShaarActivationGuard()?.setHasActiveAgentTabs(!names.isEmpty)
      ends[tab]?.cancel()
      ends[tab] = Task { [weak self, lasting] in
        do { try await Task.sleep(for: lasting) } catch { return }
        guard let self, work[tab] == nil else { return }
        forget(tab)
      }
    }

    private func forget(_ tab: UUID) {
      ends.removeValue(forKey: tab)?.cancel()
      names[tab] = nil
      ARCShaarActivationGuard()?.setHasActiveAgentTabs(!names.isEmpty)
      opened[tab] = nil
      notes[tab] = nil
      sessions[tab] = nil
      onForgotten?(tab)
      // Nobody sees this dialog and nobody will answer it. The page would wait for ever.
      if let dialog = dialogs[tab], !dialog.isShown { answer(dialog, false, nil) }
    }

    func note(_ tab: UUID, openedBy opener: UUID) {
      if names[opener] != nil { opened[opener, default: []].append(tab) }
    }

    /// Gives them once.
    func takeOpened(by tab: UUID) -> [UUID] { opened.removeValue(forKey: tab) ?? [] }

    /// Tells the agent in `tab` why a blocking page question stopped its turn.
    func reportPageQuestion(in tab: UUID, asking what: String) {
      end(
        tab,
        for: AgentError(
          .dialogOpen, "The page asks for \(what). The user has to answer in Shaar."))
    }

    /// Records a non-blocking page question as a note on the agent's reply without aborting it.
    func notePageQuestion(in tab: UUID, asking what: String) {
      guard names[tab] != nil else { return }
      let message = "The page asks for \(what). The user has to answer in Shaar."
      if notes[tab]?.contains(message) != true {
        notes[tab, default: []].append(message)
      }
    }

    /// Gives and clears pending non-blocking notes for `tab`.
    func takeNotes(in tab: UUID) -> [String] {
      notes.removeValue(forKey: tab) ?? []
    }

    private func end(_ tab: UUID, for reason: AgentError) {
      for id in (work[tab] ?? [:]).keys {
        work[tab]?[id]?.reason = reason
        work[tab]?[id]?.cancel()
      }
    }
  }

  // What the user does.
  extension AgentTabUse {
    private static let takenBack = AgentError(
      .stoppedByUser, "The user took this tab back. Ask the user, or work in another tab.")

    func stop(_ tab: UUID) {
      stopped.insert(tab)
      agentInputUntil[tab] = nil
      activeAgentInputs[tab] = nil
      end(tab, for: Self.takenBack)
      forget(tab)
      onTakenBack?(tab)
    }

    func allow(_ tab: UUID) { stopped.remove(tab) }

    func keepStopped(only open: Set<UUID>) {
      if !stopped.isSubset(of: open) { stopped.formIntersection(open) }
    }

    /// Called when AI control goes off or Shaar quits.
    func endAll(for reason: AgentError = .isSwitchedOff) {
      for tab in Set(names.keys).union(work.keys) {
        end(tab, for: reason)
        forget(tab)
      }
      stopped = []
      notes = [:]
      agentInputUntil = [:]
      activeAgentInputs = [:]
      ARCShaarActivationGuard()?.clearAgentInput()
      ARCShaarActivationGuard()?.setHasActiveAgentTabs(false)
    }
  }

  // What the pages ask.
  extension AgentTabUse {
    /// Keeps the dialog of a page for an agent. False if there is no agent and no window shows it.
    func keep(
      _ request: JavaScriptDialogRequest, isShown: Bool,
      answer: @escaping (Bool, String?) -> Void
    ) -> Bool {
      guard isShown || names[request.tabID] != nil else { return false }
      let dialog = Dialog(request: request, isShown: isShown, answer: answer)
      dialogs[request.tabID] = dialog
      end(request.tabID, for: dialog.error)
      return true
    }

    /// The dialog of this tab that no window shows yet.
    func hiddenDialog(in tab: UUID) -> JavaScriptDialogRequest? {
      dialogs[tab].flatMap { $0.isShown ? nil : $0.request }
    }

    /// Chromium bounds the number of dialogs. Scan those, even if hundreds of tabs are closing.
    func hasHiddenLeaveQuestion(in tabs: Set<UUID>) -> Bool {
      dialogs.contains { tab, dialog in
        !dialog.isShown && dialog.request.kind == .beforeUnload && tabs.contains(tab)
      }
    }

    func dialogIsShown(in tab: UUID) { dialogs[tab]?.isShown = true }

    /// The dialog was answered, or its page is gone.
    func forgetDialog(_ id: String) {
      dialogs = dialogs.filter { $0.value.request.id != id }
    }

    /// Gives what was answered, or nil if this tab shows no dialog.
    func answerDialog(
      in tab: UUID, accepting isAccepted: Bool, text: String?
    ) -> JavaScriptDialogRequest? {
      guard let dialog = dialogs[tab] else { return nil }
      // An alert has only one button.
      let accepts = isAccepted || dialog.request.kind == .alert
      let input = dialog.request.kind == .prompt ? text ?? dialog.request.defaultPrompt : nil
      answer(dialog, accepts, accepts ? input : nil)
      return dialog.request
    }

    private func answer(_ dialog: Dialog, _ isAccepted: Bool, _ input: String?) {
      dialogs[dialog.request.tabID] = nil
      dialog.answer(isAccepted, input)
    }
  }
  extension AgentRequest {
    /// Whether this command sends input or executes script in the page (as opposed to read-only
    /// commands like snapshot, text, screenshot, wait, console, or network).
    var isPageInput: Bool {
      switch method {
      case .click, .fill, .type, .press, .choose, .drag, .hover, .scroll, .upload, .eval, .dialog:
        return true
      case .text:
        return text("webmcp") == "call"
      default:
        return false
      }
    }
  }
#endif
