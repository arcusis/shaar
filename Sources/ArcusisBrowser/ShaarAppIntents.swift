// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppIntents
import Foundation

struct ShaarSpaceEntity: AppEntity {
  static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Space")
  static let defaultQuery = ShaarSpaceQuery()

  let id: UUID
  @Property(title: "Name") var name: String
  @Property(title: "Profile Name") var profileName: String

  init(id: UUID, name: String, profileName: String) {
    self.id = id
    self.name = name
    self.profileName = profileName
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(name)", subtitle: "\(profileName)")
  }
}

struct ShaarSpaceQuery: EnumerableEntityQuery {
  @MainActor func allEntities() async throws -> [ShaarSpaceEntity] {
    try ShaarIntentRouter.spaces()
  }

  @MainActor func entities(for identifiers: [UUID]) async throws -> [ShaarSpaceEntity] {
    let spaces = try Dictionary(
      uniqueKeysWithValues: ShaarIntentRouter.spaces().map { ($0.id, $0) })
    return identifiers.compactMap { spaces[$0] }
  }
}

struct ShaarFocusFilterIntent: SetFocusFilterIntent {
  static let title: LocalizedStringResource = "Choose a Space"
  static let description = IntentDescription(
    "Switch to a Space and its profile when this Focus turns on. Leave the Space empty to keep the current one."
  )

  @Parameter(title: "Space") var space: ShaarSpaceEntity?

  var displayRepresentation: DisplayRepresentation {
    space?.displayRepresentation ?? DisplayRepresentation(title: "Keep Current Space")
  }

  @MainActor func perform() async throws -> some IntentResult {
    try ShaarIntentRouter.applyFocus(space?.id)
    return .result()
  }
}

struct ShaarOpenURLIntent: AppIntent {
  static let title: LocalizedStringResource = "Open URL in Space"
  static let supportedModes: IntentModes = .foreground

  @Parameter(title: "URL") var url: URL
  @Parameter(title: "Space") var space: ShaarSpaceEntity

  static var parameterSummary: some ParameterSummary {
    Summary("Open \(\.$url) in \(\.$space)")
  }

  @MainActor func perform() async throws -> some IntentResult {
    try ShaarIntentRouter.select(space.id, opening: url)
    return .result()
  }
}

struct ShaarSwitchSpaceIntent: AppIntent {
  static let title: LocalizedStringResource = "Switch to Space"
  static let supportedModes: IntentModes = .foreground

  @Parameter(title: "Space") var space: ShaarSpaceEntity

  static var parameterSummary: some ParameterSummary {
    Summary("Switch to \(\.$space)")
  }

  @MainActor func perform() async throws -> some IntentResult {
    try ShaarIntentRouter.select(space.id)
    return .result()
  }
}

struct ShaarListSpacesIntent: AppIntent {
  static let title: LocalizedStringResource = "List Spaces"

  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[ShaarSpaceEntity]> {
    .result(value: try ShaarIntentRouter.spaces())
  }
}

struct ShaarAppShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: ShaarOpenURLIntent(), phrases: ["Open a URL in a \(.applicationName) Space"],
      shortTitle: "Open URL in Space", systemImageName: "link")
    AppShortcut(
      intent: ShaarSwitchSpaceIntent(), phrases: ["Switch Spaces in \(.applicationName)"],
      shortTitle: "Switch to Space", systemImageName: "square.stack")
    AppShortcut(
      intent: ShaarListSpacesIntent(), phrases: ["List Spaces in \(.applicationName)"],
      shortTitle: "List Spaces", systemImageName: "list.bullet")
  }
}

enum ShaarIntentError: LocalizedError, CustomLocalizedStringResourceConvertible {
  case unavailable
  case missingSpace
  case invalidURL

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .unavailable: "Shaar is unavailable. Try opening it again."
    case .missingSpace: "This Space is no longer available. Choose another Space."
    case .invalidURL: "Enter an HTTP or HTTPS URL without credentials."
    }
  }

  var errorDescription: String? { String(localized: localizedStringResource) }
}

/// Keeps the metadata declarations independent of Chromium and window state.
@MainActor
protocol ShaarIntentHost: AnyObject {
  func intentSpaces() throws -> [ShaarSpaceEntity]
  func selectIntentSpace(_ id: UUID, opening url: URL?, foreground: Bool) throws
}

@MainActor
enum ShaarIntentRouter {
  private static weak var host: (any ShaarIntentHost)?
  private static var initialFocus: Task<Void, Never>?

  @discardableResult
  static func start(
    in browser: any ShaarIntentHost,
    currentFocus: @escaping @Sendable () async throws -> UUID? = {
      try await ShaarFocusFilterIntent.current.space?.id
    }
  ) -> Task<Void, Never> {
    initialFocus?.cancel()
    host = browser
    // If an intent arrives during launch, it takes precedence over the initial Focus.
    let task = Task {
      guard let id = try? await currentFocus(), !Task.isCancelled else { return }
      try? host?.selectIntentSpace(id, opening: nil, foreground: false)
    }
    initialFocus = task
    return task
  }

  static func stop() {
    initialFocus?.cancel()
    initialFocus = nil
    host = nil
  }

  static func spaces() throws -> [ShaarSpaceEntity] {
    guard let host else { throw ShaarIntentError.unavailable }
    return try host.intentSpaces()
  }

  static func applyFocus(_ id: UUID?) throws {
    guard let id else {
      initialFocus?.cancel()
      return
    }
    try select(id, foreground: false)
  }

  static func select(_ id: UUID, opening url: URL? = nil, foreground: Bool = true) throws {
    initialFocus?.cancel()
    guard let host else { throw ShaarIntentError.unavailable }
    try host.selectIntentSpace(id, opening: url, foreground: foreground)
  }
}
