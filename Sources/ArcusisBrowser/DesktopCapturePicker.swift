// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreGraphics
import ScreenCaptureKit
import SwiftUI

struct DesktopCaptureSource: Identifiable, Equatable {
  private static let maximumDisplayNameLength = 120
  private static let bidirectionalFormattingScalars: Set<UInt32> = [
    0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
    0x2066, 0x2067, 0x2068, 0x2069,
  ]

  enum Kind: Equatable { case display, window, tab }
  let id: String
  let name: String
  let kind: Kind
  var isRequestingTab = false

  /// These open the picker of macOS.
  static let anyWindow = "window"
  static let anyScreen = "screen"
  var opensSystemPicker: Bool { Self.opensSystemPicker(id) }

  static func opensSystemPicker(_ id: String) -> Bool { id == anyWindow || id == anyScreen }

  static func kind(forToken token: String) -> Kind? {
    if token == anyWindow { return .window }
    if token == anyScreen { return .display }
    let parts = token.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[2] == "0" else { return nil }
    switch parts[0] {
    case "tab":
      guard let id = UUID(uuidString: String(parts[1])),
        id.uuidString.caseInsensitiveCompare(String(parts[1])) == .orderedSame
      else { return nil }
      return .tab
    case "window", "screen":
      guard let value = UInt32(parts[1]), value > 0, String(value) == String(parts[1]) else {
        return nil
      }
      return parts[0] == "window" ? .window : .display
    default: return nil
    }
  }

  static func isValidToken(_ token: String) -> Bool { kind(forToken: token) != nil }

  var systemImageName: String {
    switch kind {
    case .display: "display"
    case .window: "macwindow"
    case .tab: "rectangle.on.rectangle"
    }
  }

  private var displayName: String {
    let visibleScalars = String.UnicodeScalarView(
      name.unicodeScalars.filter { !Self.bidirectionalFormattingScalars.contains($0.value) })
    let singleLine = String(visibleScalars).split(whereSeparator: \.isWhitespace).joined(
      separator: " ")
    guard singleLine.count > Self.maximumDisplayNameLength else { return singleLine }
    return String(singleLine.prefix(Self.maximumDisplayNameLength - 1)) + "…"
  }
}

struct DesktopCaptureSettingsButton {
  let title: String
  let action: () -> Void
}

@MainActor
final class DesktopCaptureSourceLoadCoordinator {
  private(set) var generation = 0

  func beginLoad() -> Int {
    generation += 1
    return generation
  }
}

@MainActor
struct DesktopCapturePicker: View {
  let request: DesktopCaptureRequest
  let store: BrowserStore
  private let hasScreenRecordingAccess: () -> Bool
  private let requestScreenRecordingAccess: () -> Bool
  private let shareableContent: () async throws -> SCShareableContent
  private let screenSourcesProvider: (@MainActor () async throws -> [DesktopCaptureSource])?
  private let openSettings: (URL) -> Void
  @State private var sources: [DesktopCaptureSource] = []
  @State private var loading = true
  @State private var sharesSound = true
  @State private var error: String?
  @State private var note: String?
  @State private var needsScreenRecordingAccess = false
  @State private var settingsAction: DesktopCaptureSettingsAction?
  @State private var sourceLoadCoordinator: DesktopCaptureSourceLoadCoordinator

  init(
    request: DesktopCaptureRequest,
    store: BrowserStore,
    hasScreenRecordingAccess: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
    requestScreenRecordingAccess: @escaping () -> Bool = { CGRequestScreenCaptureAccess() },
    shareableContent: @escaping () async throws -> SCShareableContent = {
      try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    },
    screenSourcesProvider: (@MainActor () async throws -> [DesktopCaptureSource])? = nil,
    sourceLoadCoordinator: DesktopCaptureSourceLoadCoordinator =
      DesktopCaptureSourceLoadCoordinator(),
    openSettings: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }
  ) {
    self.request = request
    self.store = store
    self.hasScreenRecordingAccess = hasScreenRecordingAccess
    self.requestScreenRecordingAccess = requestScreenRecordingAccess
    self.shareableContent = shareableContent
    self.screenSourcesProvider = screenSourcesProvider
    _sourceLoadCoordinator = State(initialValue: sourceLoadCoordinator)
    self.openSettings = openSettings
  }

  func settingsButton(for needsAccess: Bool) -> DesktopCaptureSettingsButton? {
    guard needsAccess,
      let url = MacPermission.screenRecording.settingsURL
    else { return nil }
    return DesktopCaptureSettingsButton(
      title: PanelsL10n.string("Open Settings"),
      action: { openSettings(url) })
  }

  var pickerContent: DesktopCapturePickerContent {
    pickerContent(error: error, note: note)
  }

  func pickerContent(error displayedError: String?, note displayedNote: String?)
    -> DesktopCapturePickerContent
  {
    DesktopCapturePickerContent(
      request: request,
      sources: sources,
      loading: loading,
      error: displayedError,
      note: displayedNote,
      onRetry: { await reloadSources() },
      needsScreenRecordingAccess: needsScreenRecordingAccess,
      settingsButton: settingsButton(for: needsScreenRecordingAccess),
      settingsAction: settingsAction,
      sharesSound: $sharesSound,
      onSelect: {
        guard store.consentTakesYes else { return }
        store.resolveDesktopCapture(request.id, sourceID: $0, sharesSound: sharesSound)
      },
      onCancel: { store.resolveDesktopCapture(request.id, sourceID: nil) }
    )
  }

  var body: some View {
    pickerContent
      .padding(24)
      .frame(width: 480)
      .task { await loadSources() }
      .interactiveDismissDisabled()
  }

  func loadSources() async {
    guard !Task.isCancelled else { return }
    let loadGeneration = sourceLoadCoordinator.beginLoad()
    let ownTabs = store.tabsToShare(for: request)
    let tabs =
      request.usesSystemPicker ? DesktopCaptureCatalog.withSystemChoices(ownTabs) : ownTabs
    var screens: [DesktopCaptureSource] = []
    let wantsScreen =
      !request.usesSystemPicker && (request.allows(.display) || request.allows(.window))
    let hasAccess = !wantsScreen || hasScreenRecordingAccess()
    let screenAccessFailed =
      wantsScreen && !hasAccess && !requestScreenRecordingAccess()
    var screenEnumerationFailed = false
    if wantsScreen && !screenAccessFailed {
      do {
        if let screenSourcesProvider {
          screens = try await screenSourcesProvider()
        } else {
          screens = try await screenSources(from: shareableContent())
        }
        guard !Task.isCancelled,
          sourceLoadCoordinator.generation == loadGeneration
        else { return }
      } catch {
        guard !Task.isCancelled,
          sourceLoadCoordinator.generation == loadGeneration
        else { return }
        screenEnumerationFailed = true
      }
    }
    guard !Task.isCancelled,
      sourceLoadCoordinator.generation == loadGeneration
    else { return }
    let listing = DesktopCaptureCatalog.listing(
      tabs: DesktopCaptureCatalog.allowedSources(tabs, for: request),
      screens: DesktopCaptureCatalog.allowedSources(screens, for: request),
      screenAccessFailed: screenAccessFailed,
      screenEnumerationFailed: screenEnumerationFailed)
    needsScreenRecordingAccess = screenAccessFailed
    sources = listing.sources
    store.setDesktopCaptureSources(listing.sources.map(\.id), for: request.id)
    settingsAction = DesktopCaptureCatalog.settingsAction(for: listing)
    error = listing.error.map(PanelsL10n.string)
    note = listing.note.map(PanelsL10n.string)
    loading = false
  }

  private func reloadSources() async {
    loading = true
    error = nil
    note = nil
    await loadSources()
  }

  private func screenSources(from content: SCShareableContent) -> [DesktopCaptureSource] {
    let windows = content.windows.compactMap { window -> DesktopCaptureSource? in
      guard window.windowID != 0, window.isOnScreen else { return nil }
      let name = DesktopCaptureCatalog.windowName(
        owner: window.owningApplication?.applicationName, title: window.title)
      return DesktopCaptureSource(id: "window:\(window.windowID):0", name: name, kind: .window)
    }
    let displays = content.displays.map { display in
      let name: String
      if display.displayID == CGMainDisplayID() {
        name = PanelsL10n.string("Main Display")
      } else {
        name = PanelsL10n.format("Display %d", .integer(Int(display.displayID)))
      }
      return DesktopCaptureSource(
        id: "screen:\(display.displayID):0", name: name, kind: .display)
    }
    return displays + windows
  }
}

struct DesktopCapturePickerContent: View {
  static let headingTraits: AccessibilityTraits = .isHeader
  let request: DesktopCaptureRequest
  let sources: [DesktopCaptureSource]
  let loading: Bool
  let error: String?
  var note: String? = nil
  var onRetry: () async -> Void = {}
  var needsScreenRecordingAccess = false
  var settingsButton: DesktopCaptureSettingsButton? = nil
  var settingsAction: DesktopCaptureSettingsAction? = nil
  var sharesSound: Binding<Bool> = .constant(true)
  let onSelect: (String) -> Void
  let onCancel: () -> Void

  /// Only the sound of a tab can be shared.
  var offersSound: Bool { request.wantsSound && sources.contains { $0.kind == .tab } }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(PanelsL10n.string("Choose what to share"))
        .font(.title2.weight(.semibold))
        .accessibilityAddTraits(Self.headingTraits)
      Text(request.displayOrigin)
        .font(.callout).foregroundStyle(.secondary)
        .textSelection(.enabled)
        .environment(\.layoutDirection, .leftToRight)
      if let note {
        Text(note).font(.callout).foregroundStyle(.secondary)
      }
      if error != nil || note != nil {
        Button(PanelsL10n.string("Retry")) {
          Task { await onRetry() }
        }
        .accessibilityIdentifier("desktop-capture-retry")
      }
      if needsScreenRecordingAccess, let settingsButton {
        Button(settingsButton.title, action: settingsButton.action)
      }
      if loading {
        ProgressView(PanelsL10n.string("Looking for screens, windows, and tabs…"))
          .frame(maxWidth: .infinity, minHeight: 120)
      } else if let error {
        ContentUnavailableView(error, systemImage: "rectangle.dashed.badge.record")
      } else if sources.isEmpty {
        ContentUnavailableView(
          PanelsL10n.string(DesktopCaptureCatalog.emptySources), systemImage: "display")
      } else {
        List(sources) { source in
          Button {
            onSelect(source.id)
          } label: {
            Label(source.label, systemImage: source.systemImageName)
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
        .listStyle(.inset)
        .frame(minHeight: 150, maxHeight: 330)
      }
      if offersSound {
        Toggle(PanelsL10n.string("Share the tab’s sound"), isOn: sharesSound)
          .accessibilityIdentifier("desktop-capture-sound")
      }
      if !needsScreenRecordingAccess, let action = settingsAction {
        Link(action.title, destination: action.destination)
          .font(.callout)
      }
      HStack {
        Spacer()
        Button(PanelsL10n.string("Cancel"), role: .cancel) {
          onCancel()
        }
        .keyboardShortcut(.cancelAction)
      }
    }
  }
}

extension DesktopCaptureSource {
  var label: String {
    if opensSystemPicker { return name }
    switch kind {
    case .display:
      return PanelsL10n.format("Screen: %@", .string(displayName))
    case .window:
      return PanelsL10n.format("Window: %@", .string(displayName))
    case .tab:
      if isRequestingTab { return PanelsL10n.string("This Tab") }
      return PanelsL10n.format("Tab: %@", .string(displayName))
    }
  }
}
