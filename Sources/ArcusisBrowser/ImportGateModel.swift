// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Observation

/// What the import needs from the owner of all windows.
@MainActor
struct ImportGateActions {
  let workspace: BrowserWorkspaceStore
  /// The window that shows the gate.
  let windowID: UUID
  /// Deletes an empty profile together with its saved data.
  let deleteProfile: (UUID) async throws -> Void

  func undo(_ receipt: SidebarImportReceipt) async throws {
    for profileID in try workspace.undoSidebarImport(receipt) { try await deleteProfile(profileID) }
  }
}

/// The way from another browser through the gate: choose the browser, see what comes along, bring
/// it over. Nothing is read before the person chose the browser, and nothing is added before they
/// press Import.
@MainActor @Observable
final class ImportGateModel: Identifiable {
  enum Step: Equatable {
    case start
    case reading
    case found
    case choosing
    /// The import is done. The walk only shows it.
    case walking(SidebarImportReceipt)
    case arrived(SidebarImportReceipt)
    case missing(Problem)

    /// Tells the steps apart, whatever they hold.
    var number: Int {
      switch self {
      case .start: 0
      case .reading: 1
      case .found: 2
      case .choosing: 3
      case .walking: 4
      case .arrived: 5
      case .missing: 6
      }
    }
  }

  enum Problem: Equatable {
    /// Nothing at the usual place.
    case notFound
    /// The chosen file is something else, or holds no Space.
    case unreadable
  }

  /// What the gate itself has to say, because nobody looks behind it.
  enum Failure: Equatable {
    /// Nothing was added. The same button tries again.
    case importing
    /// Some of the import is still there.
    case undoing
  }

  /// A Space with its stone on the gate.
  struct Place: Identifiable {
    let space: ImportedSpace
    let profileID: String
    let preview: BrowserSpace
    /// How many tabs a folder holds, also in the folders inside it.
    let tabCounts: [UUID: Int]
    let isKnown: Bool
    var isChosen: Bool
    var leftOut: Set<UUID> = []
    var takesOpenTabs = false
    var id: String { space.id }

    init(space: ImportedSpace, profileID: String, isKnown: Bool) {
      self.space = space
      self.profileID = profileID
      self.isKnown = isKnown
      isChosen = !isKnown
      preview = space.preview
      let direct = Dictionary(grouping: preview.tabs) { $0.folderID }
      tabCounts = direct.reduce(into: [:]) { counts, group in
        for folder in space.preview.folderPath(to: group.key) {
          counts[folder.id, default: 0] += group.value.count
        }
      }
    }

    var kept: ImportedSpace { space.keeping(allBut: leftOut, openTabs: takesOpenTabs) }
  }

  private(set) var step = Step.start
  private(set) var source = BrowserImportSource.arc
  private(set) var places: [Place] = []
  private(set) var notes = ImportedSidebar.Notes()
  /// The profile in Shaar for each profile of the other browser.
  private(set) var targets: [String: SidebarImportPart.Target] = [:]
  private(set) var frontID: String?
  private(set) var isWorking = false
  private(set) var failure: Failure?
  var isChoosingFile = false
  var asksBeforeUndo = false

  let actions: ImportGateActions
  let sources: [BrowserImportSource]
  private let frontProfileID: UUID
  private let usualPlace: (BrowserImportSource) -> URL?
  private var firstChoice: BrowserImportSource?
  private var sidebar: ImportedSidebar?
  private var workspace: BrowserWorkspace { actions.workspace.workspace }

  init(
    actions: ImportGateActions, frontProfileID: UUID, sources: [BrowserImportSource] = [.arc],
    firstChoice: BrowserImportSource? = nil,
    usualPlace: @escaping (BrowserImportSource) -> URL? = {
      ImportGateModel.usualPlace(of: $0, channel: .current)
    }
  ) {
    self.actions = actions
    self.frontProfileID = frontProfileID
    self.sources = sources
    self.firstChoice = firstChoice
    self.usualPlace = usualPlace
  }

  /// The sandbox of the App Store version opens a folder only after the person chose it.
  nonisolated static func usualPlace(of source: BrowserImportSource, channel: DistributionChannel)
    -> URL?
  {
    channel == .appStore || source != .arc ? nil : ArcSidebar.usualFolder
  }

  // MARK: - Reading

  /// Reads the browser that was chosen before the gate opened, once the person sees the gate.
  func begin() async {
    guard let source = firstChoice else { return }
    firstChoice = nil
    await choose(source)
  }

  func choose(_ source: BrowserImportSource) async {
    self.source = source
    guard let place = usualPlace(source) else {
      isChoosingFile = true
      return
    }
    await read(place, problem: .notFound)
  }

  func readChosen(_ url: URL) async {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    await read(url, problem: .unreadable)
  }

  private func read(_ url: URL, problem: Problem) async {
    guard step != .reading else { return }
    empty()
    step = .reading
    guard let sidebar = try? await ArcSidebar.readOffMain(url), !sidebar.isEmpty else {
      step = .missing(problem)
      return
    }
    show(sidebar)
  }

  /// Before a browser is chosen, and when it has nothing, the gate stands open and empty.
  private func empty() {
    sidebar = nil
    places = []
    targets = [:]
    frontID = nil
    failure = nil
  }

  func show(_ sidebar: ImportedSidebar) {
    self.sidebar = sidebar
    notes = sidebar.notes
    failure = nil
    places = sidebar.profiles.flatMap { profile in
      profile.choices(from: source).map { space in
        Place(
          space: space, profileID: profile.id,
          isKnown: workspace.earlierImport(of: space) != nil)
      }
    }
    targets = Dictionary(
      uniqueKeysWithValues: sidebar.profiles.map { ($0.id, firstTarget(for: $0)) })
    frontID = (places.first(where: \.isChosen) ?? places.first)?.id
    step = .found
  }

  /// Two profiles are two accounts. Only the first one goes to the profile in front by itself.
  private func firstTarget(for profile: ImportedSidebarProfile) -> SidebarImportPart.Target {
    let earlier = profile.choices(from: source).lazy.compactMap { [workspace] in
      workspace.earlierImport(of: $0)
    }
    if let space = earlier.first { return .existing(space.profileID) }
    if profile.id == sidebar?.profiles.first?.id { return .existing(frontProfileID) }
    let sameName = profiles.first { $0.name == profile.displayName }
    return sameName.map { .existing($0.id) } ?? .new(name: profile.displayName)
  }

  // MARK: - Choosing

  var profiles: [BrowserProfile] { workspace.catalog.profiles }
  var front: Place? { places.first { $0.id == frontID } }
  var chosen: [Place] { places.filter(\.isChosen) }
  /// Said when the import could not be written to the disk. It can clear by itself.
  var storageNotice: String? { actions.workspace.storageNotice }
  var isSecondImport: Bool { places.contains(where: \.isKnown) }
  var frontFavorites: [BrowserTab] { favorites(ofProfile: front?.profileID) }

  func showPlace(_ id: String) {
    guard places.contains(where: { $0.id == id }) else { return }
    frontID = id
  }

  /// The next stone on the arch, or the one before. After the last comes the first.
  func turn(by offset: Int) {
    guard step == .found || step == .choosing,
      let index = places.firstIndex(where: { $0.id == frontID })
    else { return }
    frontID = places[(index + offset + places.count) % places.count].id
  }

  func startChoosing() {
    guard step == .found else { return }
    failure = nil
    step = .choosing
  }
  func endChoosing() { if step == .choosing { step = .found } }

  /// One step back: from choosing to what was found, from there to the browsers.
  func goBack() {
    switch step {
    case .choosing: step = .found
    case .found, .missing:
      empty()
      step = .start
    case .start, .reading, .walking, .arrived: break
    }
  }

  func updateFront(_ change: (inout Place) -> Void) {
    guard let index = places.firstIndex(where: { $0.id == frontID }) else { return }
    change(&places[index])
  }

  func toggleEntry(_ id: UUID) { updateFront { $0.leftOut.formSymmetricDifference([id]) } }

  /// Where the front Space goes. The other Spaces of its old profile go with it, because they share
  /// the accounts.
  var frontTarget: SidebarImportPart.Target? {
    get { front.flatMap { targets[$0.profileID] } }
    set { if let front, let newValue { targets[front.profileID] = newValue } }
  }

  var targetChoices: [SidebarImportPart.Target] {
    let name = sidebar?.profiles.first { $0.id == front?.profileID }?.displayName
    return profiles.map { .existing($0.id) } + (name.map { [.new(name: $0)] } ?? [])
  }

  /// What really comes along.
  var counts: ImportGateCounts {
    let spaces = chosen.map(\.kept)
    let profileIDs = Set(chosen.map(\.profileID))
    return ImportGateCounts(
      spaces: spaces.count, tabs: spaces.reduce(0) { $0 + $1.pinnedTabs.count },
      favorites: profileIDs.reduce(0) { $0 + favorites(ofProfile: $1).count })
  }

  private func favorites(ofProfile id: String?) -> [BrowserTab] {
    sidebar?.profiles.first { $0.id == id }?.favorites ?? []
  }

  // MARK: - Bringing over and undoing

  /// Adds everything at once. Without the walk the person is on the other side right away.
  func bringOver(withWalk isWalking: Bool = false) {
    guard step == .found, let first = chosen.first, let sidebar else { return }
    let parts = sidebar.profiles.compactMap { profile -> SidebarImportPart? in
      let spaces = chosen.filter { $0.profileID == profile.id }.map(\.kept)
      guard !spaces.isEmpty, let target = targets[profile.id] else { return nil }
      return SidebarImportPart(target: target, favorites: profile.favorites, spaces: spaces)
    }
    do {
      let receipt = try actions.workspace.importSidebar(parts, arrivingIn: actions.windowID)
      frontID = first.id
      step = isWalking ? .walking(receipt) : .arrived(receipt)
      failure = nil
    } catch {
      failure = .importing
    }
  }

  /// At the end of the walk, or when the person skips it.
  func arrive() {
    if case .walking(let receipt) = step { step = .arrived(receipt) }
  }

  /// Until the person has arrived. Then the gate lies on the page only.
  var coversWindow: Bool {
    if case .arrived = step { false } else { true }
  }

  /// A page that comes to the front means that the person goes on browsing: they clicked a tab, or
  /// another app opened a link. The import and its Undo change the selection too, and stay.
  func isOver(whenShowing page: UUID?) -> Bool {
    guard page != nil, !isWorking else { return false }
    if case .walking = step { return false }
    return true
  }

  /// Asks first when the person used the imported Spaces since.
  func undo() async {
    guard case .arrived(let receipt) = step, !isWorking else { return }
    if workspace.hasChanges(since: receipt) {
      asksBeforeUndo = true
    } else {
      await undoWithoutAsking()
    }
  }

  func undoWithoutAsking() async {
    guard case .arrived(let receipt) = step, !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    var problem: Failure?
    do { try await actions.undo(receipt) } catch { problem = .undoing }
    // What is known and where it goes can be different now.
    if let sidebar { show(sidebar) }
    failure = problem
  }
}

struct ImportGateCounts: Equatable {
  var spaces = 0
  var tabs = 0
  var favorites = 0
}

extension ImportedSidebarProfile {
  /// The name the person gave the profile, or that of its folder.
  var displayName: String { name ?? id }
}
