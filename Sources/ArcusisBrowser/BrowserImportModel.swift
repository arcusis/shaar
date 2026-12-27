// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import Observation
import SwiftUI

/// What the import needs from the owner of all windows.
@MainActor
struct BrowserImportActions {
  let workspace: BrowserWorkspaceStore
  /// The window that goes to the first new Space and gets the open tabs.
  let windowID: UUID
  /// Deletes an empty profile together with its saved data.
  let deleteProfile: (UUID) async throws -> Void
  /// Makes what adds bookmarks and history, one for each import. Nil where no engine can take them.
  var makeLibrary: (() -> any BrowserImportLibrary)?
  /// Tells something after the import is closed.
  var tell: (String) -> Void = { _ in }

  func undo(_ receipt: SidebarImportReceipt) async throws {
    for profileID in try workspace.undoSidebarImport(receipt) { try await deleteProfile(profileID) }
  }
}

/// The way from another browser: choose the browser, see what comes along, bring it over. Setup and
/// the import sheet show the same model. Nothing is read before the person chose the browser, and
/// nothing is added before they press Import.
@MainActor @Observable
final class BrowserImportModel: Identifiable {
  enum Step: Equatable {
    case start
    /// macOS opens this folder only after the person chose it in the file panel.
    case permission
    case reading
    case found
    case arrived(SidebarImportReceipt)
    case missing(Problem)
    /// macOS keeps the folder closed. After the person chose it by hand and it is still closed,
    /// only System Settings can open it.
    case refused(isLastWay: Bool)
  }

  enum Problem: Equatable {
    /// Nothing at the usual place.
    case notFound
    /// The chosen file is something else, or holds nothing to import.
    case unreadable
  }

  /// What the import itself has to say, because nobody looks behind it.
  enum Failure: Equatable {
    /// Nothing was added. The same button tries again.
    case importing
    /// Some of the import is still there.
    case undoing
  }

  /// The kinds of things that a browser can bring.
  enum Content: CaseIterable { case bookmarks, history, pinnedTabs, openTabs }

  /// A Space of the other browser. Chrome and its relatives have a profile where Arc has Spaces.
  struct Place: Identifiable {
    let space: ImportedSpace
    let profileID: String
    let preview: BrowserSpace
    /// How many tabs a folder holds, also in the folders inside it.
    let tabCounts: [UUID: Int]
    let isKnown: Bool
    var isChosen: Bool
    var leftOut: Set<UUID> = []
    /// A returning profile can add library items independently of the new profiles.
    var libraryOnly: Library?
    /// Whether there is something to look at and to leave out.
    var hasEntries: Bool { !preview.tabs.isEmpty || !preview.folders.isEmpty }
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

    func isLeftOut(folder: UUID?) -> Bool {
      preview.folderPath(to: folder).contains { leftOut.contains($0.id) }
    }

    fileprivate func kept(_ contents: Set<Content>) -> ImportedSpace {
      let hidden =
        contents.contains(.pinnedTabs)
        ? leftOut : Set(space.folders.map(\.id) + space.pinnedTabs.map(\.id))
      return space.keeping(allBut: hidden, openTabs: contents.contains(.openTabs))
    }
  }

  /// Bookmarks and history of one profile of the other browser.
  struct Library {
    let batch: BrowserImportBatch
    let bookmarks: Int
    let historyPages: Int
    var selection: Set<Content> = []

    init(_ batch: BrowserImportBatch) {
      self.batch = batch
      bookmarks = batch.bookmarks.count
      historyPages = batch.history.count
    }
  }

  private(set) var step = Step.start
  private(set) var source = BrowserImportSource.arc
  private(set) var places: [Place] = []
  /// Whether a place is a profile, as in Chrome and its relatives, or a Space of Arc.
  private(set) var areProfiles = false
  private(set) var notes = ImportedSidebar.Notes()
  /// What comes along. Open tabs arrive only when the person asks for them.
  private(set) var contents: Set<Content> = [.bookmarks, .history, .pinnedTabs]
  /// The profile in Shaar for each profile of the other browser.
  private(set) var targets: [String: SidebarImportPart.Target] = [:]
  private(set) var isWorking = false
  /// Bookmarks and history are still on their way.
  @ObservationIgnored private var deliveryTask: Task<Void, Never>?
  private(set) var isDelivering = false
  private(set) var delivery: BrowserImportDelivery?
  private(set) var failure: Failure?
  var isChoosingFile = false
  @ObservationIgnored var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
  @ObservationIgnored var announce: @MainActor (String) -> Void = {
    AccessibilityNotification.Announcement($0).post()
  }
  var asksBeforeUndo = false
  /// Whether the person used what was imported, for the question before Undo.
  private(set) var wasUsed = false
  /// The import is gone from the screen. Only a delivery can still be under way.
  var isClosed = false

  let actions: BrowserImportActions
  let sources: [BrowserImportSource]
  /// Browsers without an app on this Mac. They come last and stay quiet.
  let absentSources: Set<BrowserImportSource>
  private let frontProfileID: UUID
  private let usualPlace: (BrowserImportSource) -> URL?
  private var reading: Task<BrowserImportFinding, any Error>?
  private var finding: BrowserImportFinding?
  private var libraries: [String: Library] = [:]
  /// The profiles that history went to.
  private var historyTargets: Set<UUID> = []
  private let library: (any BrowserImportLibrary)?
  private var workspace: BrowserWorkspace { actions.workspace.workspace }

  init(
    actions: BrowserImportActions, frontProfileID: UUID,
    sources: [BrowserImportSource] = BrowserImportSource.offered,
    isInstalled: (BrowserImportSource) -> Bool = { $0.application != nil },
    usualPlace: @escaping (BrowserImportSource) -> URL? = {
      BrowserImportModel.usualPlace(of: $0, channel: .current)
    }
  ) {
    self.actions = actions
    library = actions.makeLibrary?()
    self.frontProfileID = frontProfileID
    let absent = sources.filter { !isInstalled($0) }
    absentSources = Set(absent)
    self.sources = sources.filter { !absent.contains($0) } + absent
    self.usualPlace = usualPlace
  }

  /// The sandbox of the App Store version opens a folder only after the person chose it, and macOS
  /// does the same with the folder of Safari.
  nonisolated static func usualPlace(of source: BrowserImportSource, channel: DistributionChannel)
    -> URL?
  {
    guard channel != .appStore else { return nil }
    return source == .arc ? ArcSidebar.usualFolder : BrowserProfileList.usualFolder(of: source)
  }

  // MARK: - Reading

  func choose(_ source: BrowserImportSource) async {
    guard step != .reading else { return }
    self.source = source
    guard let place = usualPlace(source) else {
      empty()
      step = .permission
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
    let work = Task { [source] in
      try await BrowserImportFinding.read(url, source: source, isChosen: problem == .unreadable)
    }
    reading = work
    let result = await work.result
    guard reading == work else { return }
    reading = nil
    do {
      let finding = try result.get()
      guard !finding.isEmpty else { throw BrowserImport.ImportError.unsupported }
      show(finding)
    } catch BrowserImport.ImportError.accessDenied {
      step = .refused(isLastWay: isLastWay)
    } catch {
      step = .missing(problem)
    }
  }

  private func empty() {
    reading?.cancel()
    reading = nil
    finding = nil
    libraries = [:]
    places = []
    targets = [:]
    failure = nil
  }

  func show(_ finding: BrowserImportFinding) {
    self.finding = finding
    let sidebar = finding.sidebar
    libraries = finding.libraries.mapValues(Library.init)
    areProfiles = finding.areProfiles
    delivery = nil
    historyTargets = []
    failure = nil
    notes = sidebar.notes
    places = sidebar.profiles.flatMap { profile in
      profile.choices(from: source).map { space in
        var place = Place(
          space: space, profileID: profile.id,
          isKnown: workspace.earlierImport(of: space) != nil)
        if areProfiles, place.isKnown, let library = libraries[profile.id],
          library.bookmarks + library.historyPages > 0
        {
          place.libraryOnly = library
        }
        return place
      }
    }
    targets = Dictionary(
      uniqueKeysWithValues: sidebar.profiles.map { ($0.id, firstTarget(for: $0)) })
    step = .found
  }

  /// Two profiles are two accounts. Only the first one goes to the profile in front by itself.
  private func firstTarget(for profile: ImportedSidebarProfile) -> SidebarImportPart.Target {
    let earlier = profile.choices(from: source).lazy.compactMap { [workspace] in
      workspace.earlierImport(of: $0)
    }
    if let space = earlier.first { return .existing(space.profileID) }
    if profile.id == finding?.sidebar.profiles.first?.id { return .existing(frontProfileID) }
    let sameName = profiles.first { $0.name == profile.displayName }
    return sameName.map { .existing($0.id) } ?? .new(name: profile.displayName)
  }

  // MARK: - Choosing

  var profiles: [BrowserProfile] { workspace.catalog.profiles }
  var chosen: [Place] { places.filter { $0.isChosen && $0.libraryOnly == nil } }
  private var returning: [Place] {
    places.filter { $0.libraryOnly?.selection.isEmpty == false }
  }
  /// Said when the import could not be written to the disk. It can clear by itself.
  var storageNotice: String? { actions.workspace.storageNotice }
  var isSecondImport: Bool { places.contains(where: \.isKnown) }
  /// What the other browser could not give in full, each kind once.
  var warnings: [BrowserImportWarning] {
    chosenLibraries.flatMap(\.batch.warnings).reduce(into: []) { known, warning in
      if !known.contains(warning) { known.append(warning) }
    }
  }

  /// The other browser keeps the tabs of a chosen profile to itself.
  var locksTabs: Bool {
    chosen.contains { finding?.profilesWithoutTabs.contains($0.profileID) == true }
  }

  func updatePlace(_ id: String, _ change: (inout Place) -> Void) {
    guard step == .found, let index = places.firstIndex(where: { $0.id == id }) else { return }
    change(&places[index])
  }

  func toggleEntry(_ entry: UUID, in id: String) {
    updatePlace(id) { $0.leftOut.formSymmetricDifference([entry]) }
  }

  /// How many of this kind the chosen Spaces hold, whether they come along or not.
  func amount(of content: Content) -> Int {
    switch content {
    case .bookmarks: chosenLibraries.reduce(0) { $0 + $1.bookmarks }
    case .history: chosenLibraries.reduce(0) { $0 + $1.historyPages }
    case .pinnedTabs: chosen.reduce(0) { $0 + $1.space.pinnedTabs.count }
    case .openTabs: chosen.reduce(0) { $0 + $1.space.openTabs.count }
    }
  }

  func take(_ content: Content, _ isTaken: Bool) {
    guard step == .found else { return }
    if isTaken { contents.insert(content) } else { contents.remove(content) }
  }

  /// All Spaces of one profile go to the same place, because they share the accounts.
  func setTarget(_ target: SidebarImportPart.Target, for place: Place) {
    targets[place.profileID] = target
  }

  func targetChoices(for place: Place) -> [SidebarImportPart.Target] {
    let name = finding?.sidebar.profiles.first { $0.id == place.profileID }?.displayName
    return profiles.map { .existing($0.id) } + (name.map { [.new(name: $0)] } ?? [])
  }

  /// One step back, to the browsers.
  func goBack() {
    switch step {
    case .permission, .reading, .found, .missing, .refused:
      empty()
      step = .start
    case .start, .arrived: break
    }
  }

  /// What really comes along.
  var counts: BrowserImportCounts {
    let spaces = chosen.map { $0.kept(contents) }
    let favorites = chosenProfiles.reduce(0) { $0 + $1.favorites.count }
    let additions = returning.compactMap(\.libraryOnly)
    let bookmarks = additions.filter { $0.selection.contains(.bookmarks) }
      .reduce(0) { $0 + $1.bookmarks }
    return BrowserImportCounts(
      spaces: spaces.count, tabs: spaces.reduce(0) { $0 + countedTabs(in: $1.pinnedTabs).count },
      favorites: contents.contains(.pinnedTabs) ? favorites : 0,
      groups: areProfiles ? spaces.reduce(0) { $0 + $1.folders.count } : 0,
      openTabs: spaces.reduce(0) { $0 + $1.openTabs.count },
      bookmarks: bookmarks + (contents.contains(.bookmarks) ? amount(of: .bookmarks) : 0),
      hasHistory: additions.contains { $0.selection.contains(.history) }
        || contents.contains(.history) && amount(of: .history) > 0,
      areProfiles: areProfiles)
  }

  /// Arc has folders of pinned tabs. In the other browsers a group is named as a group, so its tabs
  /// are not counted a second time.
  private func countedTabs(in tabs: [BrowserTab]) -> [BrowserTab] {
    areProfiles ? tabs.filter { $0.folderID == nil } : tabs
  }

  /// The profiles of the chosen Spaces, each once and in their order.
  private var chosenProfiles: [ImportedSidebarProfile] {
    let ids = Set(chosen.map(\.profileID))
    return finding?.sidebar.profiles.filter { ids.contains($0.id) } ?? []
  }

  private var chosenLibraries: [Library] { chosenProfiles.compactMap { libraries[$0.id] } }

  // MARK: - Bringing over and undoing

  /// Adds the Spaces at once. Bookmarks and history follow through the engine.
  func bringOver() {
    guard step == .found, !counts.isEmpty else { return }
    let existing = Dictionary(uniqueKeysWithValues: returning.map { ($0.profileID, $0) })
    let ids = Set(chosen.map(\.profileID)).union(existing.keys)
    let coming = finding?.sidebar.profiles.filter { ids.contains($0.id) } ?? []
    do {
      let parts = try coming.map { profile -> SidebarImportPart in
        guard let target = targets[profile.id] else { throw WorkspaceError.invalidState }
        if let known = existing[profile.id] {
          // Another window may have moved or removed the Space since the preview.
          guard let space = workspace.earlierImport(of: known.space),
            target == .existing(space.profileID)
          else { throw WorkspaceError.invalidState }
          return SidebarImportPart(target: target, favorites: [], spaces: [])
        }
        return SidebarImportPart(
          target: target, favorites: contents.contains(.pinnedTabs) ? profile.favorites : [],
          spaces: arrivingSpaces(of: profile, in: target))
      }
      let receipt = try actions.workspace.importSidebar(parts, arrivingIn: actions.windowID)
      step = .arrived(receipt)
      failure = nil
      deliver(to: receipt, from: coming.map(\.id), existing: existing)
      if !isDelivering { announceArrival() }
    } catch {
      failure = .importing
    }
  }

  /// A profile without tabs would only leave an empty Space in the sidebar. Its bookmarks and history
  /// need none when they go to a profile that is there already.
  private func arrivingSpaces(
    of profile: ImportedSidebarProfile, in target: SidebarImportPart.Target
  ) -> [ImportedSpace] {
    let spaces = chosen.filter { $0.profileID == profile.id }.map { $0.kept(contents) }
    guard areProfiles, case .existing = target else { return spaces }
    return spaces.filter { !$0.pinnedTabs.isEmpty || !$0.openTabs.isEmpty }
  }

  /// Each profile's bookmarks and history follow into the profile that its Space went to.
  private func deliver(
    to receipt: SidebarImportReceipt, from profileIDs: [String], existing: [String: Place]
  ) {
    guard let library else { return }
    let parts = zip(profileIDs, receipt.targetProfileIDs).compactMap { id, target in
      let selected = existing[id]?.libraryOnly?.selection ?? contents
      let kept = libraries[id]?.batch.keeping(
        bookmarks: selected.contains(.bookmarks), history: selected.contains(.history))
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

  /// Goes on when the person closes the import. What fails then is told in the window.
  private func run(_ work: @escaping () async -> BrowserImportDelivery) {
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
      guard !Task.isCancelled else { return }
      guard isClosed else { return announceArrival() }
      if let words = BrowserImportText().failed(result) { actions.tell(words) }
    }
  }

  private func announceArrival() {
    guard case .arrived(let receipt) = step else { return }
    let text = BrowserImportText()
    let words = text.arrived(receipt, delivery: delivery, areProfiles: areProfiles)
    announce(delivery.flatMap(text.failed) ?? words)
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
    if let finding { show(finding) }
    failure = problem
    let text = BrowserImportText()
    announce(text.string(problem == nil ? "The import is undone." : "Not everything was undone."))
  }
}

struct BrowserImportCounts: Equatable {
  var spaces = 0
  var tabs = 0
  var favorites = 0
  var groups = 0
  var openTabs = 0
  var bookmarks = 0
  var hasHistory = false
  /// Arc has Spaces, the others have profiles.
  var areProfiles = false

  /// The number of profiles says nothing by itself. A Space of Arc is worth importing without tabs.
  var isEmpty: Bool {
    (spaces == 0 || areProfiles) && !hasHistory && tabs + groups + openTabs + bookmarks == 0
  }
}

/// What a browser gave, in the same form for all of them.
struct BrowserImportFinding: Sendable {
  let sidebar: ImportedSidebar
  /// Arc has Spaces, every other browser has profiles.
  let areProfiles: Bool
  /// Bookmarks and history by the identity of the profile in `sidebar`.
  var libraries: [String: BrowserImportBatch] = [:]
  var profilesWithoutTabs: Set<String> = []

  var isEmpty: Bool { sidebar.isEmpty && libraries.isEmpty }

  /// `isChosen` says that the person picked the file or folder, so it can be a single profile too.
  static func read(_ url: URL, source: BrowserImportSource, isChosen: Bool) async throws
    -> BrowserImportFinding
  {
    if source == .arc { return try await readArc(url, isChosen: isChosen) }
    let browser =
      isChosen
      ? try await ImportedBrowser.readChosenOffMain(url, source: source)
      : try await ImportedBrowser.readOffMain(url, source: source)
    return BrowserImportFinding(browser)
  }

  /// Arc keeps its Spaces in a file of its own, and the history in a folder for each profile.
  private static func readArc(_ url: URL, isChosen: Bool) async throws -> BrowserImportFinding {
    let sidebar: ImportedSidebar
    do {
      sidebar = try await ArcSidebar.readOffMain(url)
    } catch BrowserImport.ImportError.accessDenied {
      throw BrowserImport.ImportError.accessDenied
    } catch {
      guard isChosen else { throw error }
      return BrowserImportFinding(try await ImportedBrowser.readChosenOffMain(url, source: .arc))
    }
    var finding = BrowserImportFinding(sidebar: sidebar, areProfiles: false)
    for profile in sidebar.profiles {
      let folder = url.appending(path: "User Data/\(profile.id)", directoryHint: .isDirectory)
      finding.libraries[profile.id] = try? await BrowserImport.readOffMain(folder, source: .arc)
    }
    return finding
  }
}

extension BrowserImportFinding {
  fileprivate init(_ browser: ImportedBrowser) {
    self.init(
      sidebar: browser.sidebar, areProfiles: true, libraries: browser.libraries,
      profilesWithoutTabs: browser.profilesWithoutTabs)
  }
}

extension ImportedSidebarProfile {
  /// The name the person gave the profile, or that of its folder.
  var displayName: String { name ?? id }
}
