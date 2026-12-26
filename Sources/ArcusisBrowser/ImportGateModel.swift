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
  /// Makes what adds bookmarks and history, one for each import. Nil where no engine can take them.
  var makeLibrary: (() -> any ImportGateLibrary)?
  /// Tells something after the gate is closed.
  var tell: (String) -> Void = { _ in }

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
    /// macOS keeps the folder closed. After the person chose it by hand and it is still closed,
    /// only System Settings can open it.
    case refused(isLastWay: Bool)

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
      case .refused: 7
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
    /// Bookmarks and history of a profile. Arc keeps them apart from its Spaces.
    var library: Library?
    /// Browsers other than Arc have one Space per profile. On a return visit the
    /// person can choose library parts independently, leaving the existing Space alone.
    var libraryOnly: Bool { isKnown && library != nil }
    var includesItems: Bool {
      guard libraryOnly, let library else { return isChosen }
      return library.takesBookmarks && library.bookmarks > 0
        || library.takesHistory && library.historyPages > 0
    }
    /// Whether the sidebar has something to click.
    var hasEntries: Bool { !preview.tabs.isEmpty || !preview.folders.isEmpty }
    /// The browser keeps its tabs to itself.
    var isWithoutTabs = false
    var id: String { space.id }

    struct Library {
      let batch: BrowserImportBatch
      let bookmarks: Int
      let folders: [String]
      let historyPages: Int
      var takesBookmarks = true
      var takesHistory = true

      init(_ batch: BrowserImportBatch) {
        self.batch = batch
        bookmarks = batch.bookmarks.count
        folders = batch.topFolders
        historyPages = batch.history.count
      }

      var kept: BrowserImportBatch {
        batch.keeping(bookmarks: takesBookmarks, history: takesHistory)
      }
    }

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
  var source = BrowserImportSource.arc
  private(set) var places: [Place] = []
  private(set) var notes = ImportedSidebar.Notes()
  /// The profile in Shaar for each profile of the other browser.
  private(set) var targets: [String: SidebarImportPart.Target] = [:]
  private(set) var frontID: String?
  private(set) var isWorking = false
  /// Bookmarks and history are still on their way.
  @ObservationIgnored private var deliveryTask: Task<Void, Never>?
  private(set) var isDelivering = false
  private(set) var delivery: ImportGateDelivery?
  private(set) var failure: Failure?
  var isChoosingFile = false
  @ObservationIgnored var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
  var asksBeforeUndo = false
  /// Whether the person used what was imported, for the question before Undo.
  private(set) var wasUsed = false
  /// The gate is gone. Only a delivery can still be under way.
  var isClosed = false

  let actions: ImportGateActions
  let sources: [BrowserImportSource]
  /// Browsers without an app on this Mac. They come last and stay quiet.
  let absentSources: Set<BrowserImportSource>
  private let frontProfileID: UUID
  private let usualPlace: (BrowserImportSource) -> URL?
  private var firstChoice: BrowserImportSource?
  private var sidebar: ImportedSidebar?
  /// The profiles that history went to.
  private var historyTargets: Set<UUID> = []
  private let library: (any ImportGateLibrary)?
  private var workspace: BrowserWorkspace { actions.workspace.workspace }

  init(
    actions: ImportGateActions, frontProfileID: UUID,
    sources: [BrowserImportSource] = ImportGateModel.allSources,
    isInstalled: (BrowserImportSource) -> Bool = ImportGateModel.hasApp,
    firstChoice: BrowserImportSource? = nil,
    usualPlace: @escaping (BrowserImportSource) -> URL? = {
      ImportGateModel.usualPlace(of: $0, channel: .current)
    }
  ) {
    self.actions = actions
    library = actions.makeLibrary?()
    self.frontProfileID = frontProfileID
    let absent = sources.filter { !isInstalled($0) }
    absentSources = Set(absent)
    self.sources = sources.filter { !absent.contains($0) } + absent
    self.firstChoice = firstChoice
    self.usualPlace = usualPlace
  }

  /// The sandbox of the App Store version opens a folder only after the person chose it.
  nonisolated static func usualPlace(of source: BrowserImportSource, channel: DistributionChannel)
    -> URL?
  {
    guard channel != .appStore else { return nil }
    return source == .arc ? ArcSidebar.usualFolder : BrowserProfileList.usualFolder(of: source)
  }

  nonisolated static let allSources: [BrowserImportSource] = [.arc, .chrome, .firefox, .edge]

  /// Only whether the app is there. Its data is not looked at before the person chose it.
  nonisolated static func hasApp(_ source: BrowserImportSource) -> Bool {
    let identifier =
      switch source {
      case .arc: "company.thebrowser.Browser"
      case .chrome: "com.google.Chrome"
      case .edge: "com.microsoft.edgemac"
      case .firefox: "org.mozilla.firefox"
      case .brave: "com.brave.Browser"
      case .safari: "com.apple.Safari"
      }
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) != nil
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

  /// Files & Folders in Privacy & Security, where macOS lists what it refused.
  func openSystemSettings() {
    let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
    if let url = URL(string: address) { openURL(url) }
  }

  /// The same folder again, after the person opened it in System Settings.
  func tryAgain() async { await choose(source) }

  private func read(_ url: URL, problem: Problem) async {
    guard step != .reading else { return }
    let isLastWay = if case .refused = step { problem == .unreadable } else { false }
    empty()
    step = .reading
    do {
      let browser = try await found(at: url, isChosen: problem == .unreadable)
      guard !browser.sidebar.isEmpty || !browser.libraries.isEmpty else {
        throw BrowserImport.ImportError.unsupported
      }
      show(browser.sidebar, libraries: browser.libraries, withoutTabs: browser.profilesWithoutTabs)
    } catch BrowserImport.ImportError.accessDenied {
      step = .refused(isLastWay: isLastWay)
    } catch {
      step = .missing(problem)
    }
  }

  private func found(at url: URL, isChosen: Bool) async throws -> ImportGateFinding {
    if source == .arc {
      return ImportGateFinding(sidebar: try await ArcSidebar.readOffMain(url))
    }
    let browser =
      isChosen
      ? try await ImportedBrowser.readChosenOffMain(url, source: source)
      : try await ImportedBrowser.readOffMain(url, source: source)
    return ImportGateFinding(
      sidebar: browser.sidebar, libraries: browser.libraries,
      profilesWithoutTabs: browser.profilesWithoutTabs)
  }

  /// Before a browser is chosen, and when it has nothing, the gate stands open and empty.
  private func empty() {
    sidebar = nil
    places = []
    targets = [:]
    frontID = nil
    failure = nil
  }

  func show(
    _ sidebar: ImportedSidebar, libraries: [String: BrowserImportBatch] = [:],
    withoutTabs: Set<String> = []
  ) {
    delivery = nil
    historyTargets = []
    self.sidebar = sidebar
    notes = sidebar.notes
    failure = nil
    places = sidebar.profiles.flatMap { profile in
      profile.choices(from: source).map { space in
        var place = Place(
          space: space, profileID: profile.id,
          isKnown: workspace.earlierImport(of: space) != nil)
        place.library = libraries[profile.id].map(Place.Library.init)
        if place.libraryOnly {
          place.library?.takesBookmarks = false
          place.library?.takesHistory = false
        }
        place.isWithoutTabs = withoutTabs.contains(profile.id)
        return place
      }
    }
    targets = Dictionary(
      uniqueKeysWithValues: sidebar.profiles.map { ($0.id, firstTarget(for: $0)) })
    frontID = (places.first(where: \.isChosen) ?? places.first)?.id
    step = .found
  }

  private func showAgain(_ sidebar: ImportedSidebar) {
    let libraries = Dictionary(
      places.compactMap { place in place.library.map { (place.profileID, $0.batch) } },
      uniquingKeysWith: { first, _ in first })
    show(
      sidebar, libraries: libraries,
      withoutTabs: Set(places.filter(\.isWithoutTabs).map(\.profileID)))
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
  var chosen: [Place] { places.filter(\.includesItems) }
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
    case .found, .missing, .refused:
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
    let incoming = chosen.filter { !$0.libraryOnly }
    let spaces = incoming.map(\.kept)
    let profileIDs = Set(incoming.map(\.profileID))
    let libraries = chosen.compactMap(\.library)
    return ImportGateCounts(
      spaces: spaces.count, tabs: spaces.reduce(0) { $0 + countedTabs(in: $1.pinnedTabs).count },
      favorites: profileIDs.reduce(0) { $0 + favorites(ofProfile: $1).count },
      groups: source == .arc ? 0 : spaces.reduce(0) { $0 + $1.folders.count },
      bookmarks: libraries.reduce(0) { $0 + ($1.takesBookmarks ? $1.bookmarks : 0) },
      hasHistory: libraries.contains { $0.takesHistory && $0.historyPages > 0 },
      areProfiles: source != .arc)
  }

  /// Arc has folders of pinned tabs. In the other browsers a group is named as a group, so its tabs
  /// are not counted a second time.
  private func countedTabs(in tabs: [BrowserTab]) -> [BrowserTab] {
    source == .arc ? tabs : tabs.filter { $0.folderID == nil }
  }

  private func favorites(ofProfile id: String?) -> [BrowserTab] {
    sidebar?.profiles.first { $0.id == id }?.favorites ?? []
  }

  // MARK: - Bringing over and undoing

  /// Adds everything at once. Without the walk the person is on the other side right away.
  func bringOver(withWalk isWalking: Bool = false) {
    guard step == .found, !counts.isEmpty, let first = chosen.first, let sidebar else { return }
    let selections = Dictionary(grouping: chosen, by: \.profileID)
    let profiles = sidebar.profiles.filter { selections[$0.id] != nil }
    do {
      let parts = try profiles.map { profile -> SidebarImportPart in
        guard let selected = selections[profile.id], let target = targets[profile.id] else {
          throw WorkspaceError.invalidState
        }
        if let known = selected.first(where: \.libraryOnly) {
          // A different window may have removed or moved the Space since the preview.
          guard let space = workspace.earlierImport(of: known.space),
            target == .existing(space.profileID)
          else { throw WorkspaceError.invalidState }
          return SidebarImportPart(target: target, favorites: [], spaces: [])
        }
        return SidebarImportPart(
          target: target, favorites: profile.favorites, spaces: selected.map(\.kept))
      }
      let receipt = try actions.workspace.importSidebar(parts, arrivingIn: actions.windowID)
      frontID = first.id
      step = isWalking && !receipt.isEmpty ? .walking(receipt) : .arrived(receipt)
      failure = nil
      deliver(to: receipt, from: profiles.map(\.id))
    } catch {
      failure = .importing
    }
  }

  // MARK: - Bookmarks and history

  /// Each profile's bookmarks and history follow into the profile that its Space went to.
  private func deliver(to receipt: SidebarImportReceipt, from profileIDs: [String]) {
    guard let library else { return }
    let parts = zip(profileIDs, receipt.targetProfileIDs).compactMap { id, target in
      let kept = places.first { $0.profileID == id }?.library?.kept
      return target.flatMap { target in
        kept.flatMap { $0.items.isEmpty ? nil : (profileID: target, batch: $0) }
      }
    }
    guard !parts.isEmpty else { return }
    historyTargets = Set(parts.filter { !$0.batch.history.isEmpty }.map(\.profileID))
    run { await library.add(parts) }
  }

  func deliverWhatIsMissing() {
    guard let library, delivery?.failed.isEmpty == false else { return }
    run { await library.addWhatIsMissing() }
  }

  /// Goes on when the person closes the gate. What fails then is told in the window.
  private func run(_ work: @escaping () async -> ImportGateDelivery) {
    guard !isDelivering, !isWorking else { return }
    isDelivering = true
    let tracksHistory = delivery?.failed.contains(.history) ?? !historyTargets.isEmpty
    if tracksHistory { actions.workspace.beginHistoryImport() }
    deliveryTask = Task {
      let result = await work()
      if tracksHistory { actions.workspace.endHistoryImport() }
      deliveryTask = nil
      delivery = result
      isDelivering = false
      if !Task.isCancelled, isClosed, let words = ImportGateText().failed(result) {
        actions.tell(words)
      }
    }
  }

  /// Where imported history stays after Undo, so that the person hears it first. The history of a
  /// profile that the import made goes with that profile.
  enum KeptHistory { case none, all, inOldProfiles }

  var keptHistory: KeptHistory {
    guard case .arrived(let receipt) = step, isDelivering || (delivery?.historyPages ?? 0) > 0
    else { return .none }
    let old = historyTargets.subtracting(receipt.profileIDs)
    if old.isEmpty { return .none }
    return old.count == historyTargets.count ? .all : .inOldProfiles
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
    if keptHistory != .none || workspace.hasChanges(since: receipt) {
      wasUsed = workspace.hasChanges(since: receipt)
      asksBeforeUndo = true
    } else {
      await undoWithoutAsking()
    }
  }

  func undoWithoutAsking() async {
    guard case .arrived(let receipt) = step, !isWorking else { return }
    isWorking = true
    defer { isWorking = false }
    // Wait for the in-flight mutation and its receipt before removing anything it wrote.
    deliveryTask?.cancel()
    await deliveryTask?.value
    var problem: Failure?
    if delivery != nil, await library?.undoBookmarks() == false { problem = .undoing }
    if !receipt.isEmpty {
      do { try await actions.undo(receipt) } catch { problem = .undoing }
    }
    // What is known and where it goes can be different now.
    if let sidebar { showAgain(sidebar) }
    failure = problem
  }
}

struct ImportGateCounts: Equatable {
  var spaces = 0
  var tabs = 0
  var favorites = 0
  var groups = 0
  var bookmarks = 0
  var hasHistory = false
  /// Arc has Spaces, the others have profiles.
  var areProfiles = false

  /// Without the number of profiles, which says nothing when there is only one.
  var isEmpty: Bool {
    (spaces == 0 || areProfiles && spaces == 1) && !hasHistory && tabs + groups + bookmarks == 0
  }
}

/// What a browser gave, in the same form for all of them.
struct ImportGateFinding {
  let sidebar: ImportedSidebar
  var libraries: [String: BrowserImportBatch] = [:]
  var profilesWithoutTabs: Set<String> = []
}

extension ImportedSidebarProfile {
  /// The name the person gave the profile, or that of its folder.
  var displayName: String { name ?? id }
}
