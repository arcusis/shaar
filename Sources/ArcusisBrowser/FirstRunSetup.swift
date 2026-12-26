// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI

enum FirstRunLocation: Equatable {
  case installed, diskImage, downloads

  init(application: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
    let path = application.standardizedFileURL.path
    if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") {
      self = .diskImage
    } else if path.hasPrefix(home.appending(path: "Downloads").path + "/") {
      self = .downloads
    } else {
      self = .installed
    }
  }

  var needsInstallation: Bool { self != .installed }
}

enum FirstRunState {
  static func pendingMarker(in directory: URL) throws -> URL? {
    let marker = directory.appending(path: "first-run-pending")
    let workspace = directory.appending(path: "workspace.json")
    let legacySession = directory.appending(path: "session.json")
    // A damaged workspace file is moved aside, and until the next save only its backup is there.
    let known = [workspace, workspace.appendingPathExtension("backup"), legacySession, marker]
    if !known.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data().write(to: marker, options: .atomic)
    }
    return FileManager.default.fileExists(atPath: marker.path) ? marker : nil
  }

  static func complete(_ marker: URL) throws {
    try FileManager.default.removeItem(at: marker)
  }
}

enum FirstRunBrand {
  static var name: String { name(language: .currentLaunchLanguage) }

  static func name(language: BrowserLanguage) -> String {
    language == .hebrew ? "שער" : ProductIdentity.name
  }
}

enum FirstRunStep: Int, CaseIterable {
  case welcome, importData, defaultBrowser, space, keychain, ready

  var title: String {
    switch self {
    case .welcome: SettingsL10n.format("Welcome to %@", .string(FirstRunBrand.name))
    case .importData: SettingsL10n.string("Bring your bookmarks")
    case .defaultBrowser: SettingsL10n.format("Make %@ your default", .string(FirstRunBrand.name))
    case .space: SettingsL10n.string("Make your first Space yours")
    case .keychain: SettingsL10n.string("Your passwords stay protected")
    case .ready: SettingsL10n.string("Ready to browse")
    }
  }

  var symbolName: String {
    switch self {
    case .welcome: "sparkles"
    case .importData: "square.and.arrow.down.on.square"
    case .defaultBrowser: "safari"
    case .space: "rectangle.stack"
    case .keychain: "key.icloud"
    case .ready: "checkmark.seal.fill"
    }
  }
}

/// A plain button that accepts clicks up to `margin` points outside its label without changing the
/// layout. A button on macOS takes no click outside its own bounds, whatever its content shape is,
/// so the bounds have to grow.
struct HitMarginButton<Label: View>: View {
  let margin: CGFloat
  let action: () -> Void
  @ViewBuilder let label: Label

  var body: some View {
    Button(action: action) {
      label.padding(margin).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(-margin)
  }
}

struct FirstRunSetupView: View {
  static func progressAccessibilityLabel(for step: FirstRunStep) -> String {
    SettingsL10n.format(
      "Step %d of %d", .integer(step.rawValue + 1), .integer(FirstRunStep.allCases.count))
  }

  static let stepHeadingTraits: AccessibilityTraits = .isHeader

  /// How far a click may miss a plain button. A miss drags the window instead.
  private static let skipHitMargin: CGFloat = 8
  /// Less than half the 12-point gap, so neighboring swatches never overlap.
  private static let swatchHitMargin: CGFloat = 4

  private static let brandDeepTop = Color(red: 0.03, green: 0.24, blue: 0.17)
  private static let brandDeepBottom = Color(red: 0.02, green: 0.08, blue: 0.06)

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  let store: BrowserStore
  let location: FirstRunLocation
  let onFinish: () -> Void
  @State private var step = FirstRunStep.welcome
  @State private var showImport = false
  @State private var defaultStatus = false
  @State private var defaultError: String?

  @State private var spaceName: String
  @State private var spaceTint: SpaceTint
  @State private var spaceError: String?

  init(
    store: BrowserStore, location: FirstRunLocation, initialStep: FirstRunStep = .welcome,
    onFinish: @escaping () -> Void
  ) {
    self.store = store
    self.location = location
    self.onFinish = onFinish
    _step = State(initialValue: initialStep)
    _spaceName = State(initialValue: store.session.selectedSpace.name)
    _spaceTint = State(initialValue: store.session.selectedSpace.tint)
  }

  static func defaultBrowserFailure(
    language: BrowserLanguage = .currentLaunchLanguage
  ) -> String {
    BrowserLocalization.string(
      "Could not set this app as the default browser.", table: "Settings", language: language)
  }

  private var activeAccent: Color {
    if step == .space {
      let rgb = SpaceTintRGB.color(for: spaceTint)
      return Color(
        red: Double(rgb.red) / 255.0, green: Double(rgb.green) / 255.0,
        blue: Double(rgb.blue) / 255.0)
    }
    return Color.brandEmerald
  }

  var body: some View {
    HStack(spacing: 0) {
      brandPanel
      Rectangle()
        .fill(
          colorScheme == .dark
            ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
        )
        .frame(width: 1)
        .ignoresSafeArea(.container, edges: .top)
      VStack(alignment: .leading, spacing: 0) {
        progress
        VStack(alignment: .leading, spacing: 18) {
          stepBadge
          Text(step.title)
            .font(.system(size: 28, weight: .semibold, design: .default))
            .tracking(-0.4)
            .accessibilityAddTraits(Self.stepHeadingTraits)
          stepContent
        }
        .id(step)
        .transition(
          reduceMotion
            ? .opacity
            : .asymmetric(
              insertion: .opacity.combined(with: .offset(y: 6)),
              removal: .opacity)
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 40)
        .padding(.top, 26)
        .padding(.bottom, 20)
        Rectangle()
          .fill(
            colorScheme == .dark
              ? Color.white.opacity(0.07) : Color.black.opacity(0.07)
          )
          .frame(height: 1)
        footer
          .padding(.horizontal, 32)
          .padding(.vertical, 18)
      }
      .frame(width: 479)
      .background(.regularMaterial)
    }
    .frame(width: 760, height: 500)
    .background(Color(nsColor: .windowBackgroundColor))
    .movesWindowAtEmptyParts()
    .tint(activeAccent)
    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.88), value: step)
    .animation(
      reduceMotion ? nil : .easeInOut(duration: 0.25), value: spaceTint
    )
    .sheet(isPresented: $showImport) {
      LibraryPanel(
        store: store, profileID: store.session.selectedSpace.profileID, section: .bookmarks
      )
      .shellLocalization()
    }
    .onAppear { refreshDefaultStatus() }
  }

  private var stepBadge: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 11, style: .continuous)
        .fill(activeAccent.opacity(colorScheme == .dark ? 0.16 : 0.12))
        .overlay(
          RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(activeAccent.opacity(0.28), lineWidth: 1)
        )
      Image(systemName: step.symbolName)
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(activeAccent)
    }
    .frame(width: 38, height: 38)
    .accessibilityHidden(true)
  }

  /// Reaches the window's top edge, behind the title bar. The glow stays behind the icon, which
  /// starts below the title bar.
  private var brandBackdrop: some View {
    GeometryReader { panel in
      let titleBar = panel.safeAreaInsets.top
      let glowCenter = UnitPoint(
        x: 0.36, y: (titleBar + panel.size.height * 0.32) / (titleBar + panel.size.height))
      ZStack {
        LinearGradient(
          colors: [Self.brandDeepTop, Self.brandDeepBottom],
          startPoint: .topLeading, endPoint: .bottomTrailing)
        RadialGradient(
          colors: [activeAccent.opacity(0.36), activeAccent.opacity(0.08), .clear],
          center: glowCenter,
          startRadius: 8, endRadius: 210)
        RadialGradient(
          colors: [Color.white.opacity(0.08), .clear],
          center: .topLeading,
          startRadius: 0, endRadius: 180)
      }
      .ignoresSafeArea(.container, edges: .top)
    }
  }

  private var brandPanel: some View {
    VStack(alignment: .leading, spacing: 0) {
      Spacer().frame(height: 52)
      ZStack {
        Circle()
          .fill(activeAccent.opacity(0.24))
          .frame(width: 96, height: 96)
          .blur(radius: 18)
        Image(nsImage: Self.brandIcon)
          .resizable()
          .interpolation(.high)
          .frame(width: 78, height: 78)
          .shadow(color: Color.black.opacity(0.42), radius: 16, x: 0, y: 10)
          .shadow(color: activeAccent.opacity(0.25), radius: 22, x: 0, y: 2)
      }
      .accessibilityHidden(true)
      if step == .space {
        liveSpacePreview
          .padding(.top, 26)
          .transition(.opacity)
      }
      Spacer()
      VStack(alignment: .leading, spacing: 6) {
        Text(verbatim: "שער")
          .font(.system(size: 46, weight: .semibold, design: .rounded))
          .foregroundStyle(
            LinearGradient(
              colors: [.white, Color.white.opacity(0.84)],
              startPoint: .top, endPoint: .bottom))
        Text(SettingsL10n.string("A gateway to your web."))
          .font(.system(size: 15, weight: .regular))
          .foregroundStyle(.white.opacity(0.76))
      }
    }
    .padding(.horizontal, 30)
    .padding(.bottom, 30)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .frame(width: 280)
    .frame(maxHeight: .infinity)
    .clipped()
    .background { brandBackdrop }
  }

  private var liveSpacePreview: some View {
    let trimmed = spaceName.trimmingCharacters(in: .whitespacesAndNewlines)
    let display = trimmed.isEmpty ? store.session.selectedSpace.name : trimmed
    return HStack(spacing: 10) {
      Circle()
        .fill(activeAccent)
        .frame(width: 10, height: 10)
        .shadow(color: activeAccent.opacity(0.6), radius: 4)
      Text(display)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white.opacity(0.92))
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .background(
      Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
    )
    .accessibilityHidden(true)
  }

  private var progress: some View {
    HStack(spacing: 6) {
      ForEach(FirstRunStep.allCases, id: \.self) { item in
        let isCurrent = item == step
        let isCompleted = item.rawValue < step.rawValue
        Capsule()
          .fill(
            isCurrent
              ? activeAccent
              : isCompleted
                ? activeAccent.opacity(0.45)
                : Color.secondary.opacity(0.22)
          )
          .frame(width: isCurrent ? 28 : 10, height: 4)
      }
      Spacer()
    }
    .padding(.horizontal, 40)
    .padding(.top, 26)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Self.progressAccessibilityLabel(for: step))
    .accessibilityAddTraits(.updatesFrequently)
  }

  private static var brandIcon: NSImage {
    let bundled = Bundle.main.url(forResource: "Shaar", withExtension: "icns")
    let preview = URL(filePath: "Resources/Branding/Shaar.icns")
    return NSImage(contentsOf: bundled ?? preview) ?? NSImage()
  }

  @ViewBuilder private var stepContent: some View {
    switch step {
    case .welcome:
      VStack(alignment: .leading, spacing: 16) {
        Text(SettingsL10n.string("A calm place for your tabs, bookmarks, and Spaces."))
          .font(.body)
          .foregroundStyle(.secondary)
          .lineSpacing(3)
        if location.needsInstallation { installationGuidance }
      }
    case .importData:
      VStack(alignment: .leading, spacing: 18) {
        Text(
          SettingsL10n.string(
            "Open your Library to import bookmarks and history from another browser. You can do this later, too."
          )
        )
        .font(.body)
        .foregroundStyle(.secondary)
        .lineSpacing(3)
        if store.importGate == nil {
          Button(SettingsL10n.string("Open Library Import…")) { showImport = true }
            .buttonStyle(.bordered)
            .controlSize(.large)
        } else {
          Label(
            SettingsL10n.string("Your import from Arc opens when this setup is done."),
            systemImage: "checkmark.circle")
        }
      }
    case .defaultBrowser:
      VStack(alignment: .leading, spacing: 18) {
        Text(
          SettingsL10n.format(
            "Choose %@ for links opened from other apps. You can change this in macOS Settings anytime.",
            .string(FirstRunBrand.name))
        )
        .font(.body)
        .foregroundStyle(.secondary)
        .lineSpacing(3)
        if location.needsInstallation {
          Text(
            SettingsL10n.format(
              "Move %@ to Applications before setting it as your default browser.",
              .string(FirstRunBrand.name))
          )
          .foregroundStyle(.secondary)
        } else if defaultStatus {
          Label(
            SettingsL10n.format("%@ is your default browser", .string(FirstRunBrand.name)),
            systemImage: "checkmark.circle.fill"
          )
          .font(.callout.weight(.medium))
          .foregroundStyle(Color.brandEmerald)
        } else {
          Button(SettingsL10n.string("Set as Default Browser")) { setDefault() }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        if let defaultError { Text(defaultError).foregroundStyle(.red).font(.callout) }
      }
    case .space:
      VStack(alignment: .leading, spacing: 18) {
        Text(
          SettingsL10n.string(
            "Spaces keep different parts of your web in reach. Start with a name you recognize.")
        )
        .font(.body)
        .foregroundStyle(.secondary)
        .lineSpacing(3)
        TextField(SettingsL10n.string("Space name"), text: $spaceName)
          .textFieldStyle(.plain)
          .font(.system(size: 15, weight: .regular))
          .padding(.horizontal, 14)
          .padding(.vertical, 11)
          .background(
            colorScheme == .dark
              ? Color.white.opacity(0.06) : Color.black.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .strokeBorder(activeAccent.opacity(0.55), lineWidth: 1.25)
          )
          .accessibilityLabel(SettingsL10n.string("Space name"))
          .accessibilityIdentifier("firstRun.spaceName")
        HStack(spacing: 12) {
          ForEach(SpaceTint.allCases, id: \.self) { tint in
            let rgb = SpaceTintRGB.color(for: tint)
            let swatch = Color(
              red: Double(rgb.red) / 255.0, green: Double(rgb.green) / 255.0,
              blue: Double(rgb.blue) / 255.0)
            let selected = tint == spaceTint
            HitMarginButton(margin: Self.swatchHitMargin) {
              spaceTint = tint
            } label: {
              Circle()
                .fill(swatch)
                .frame(width: 24, height: 24)
                .overlay(
                  Circle()
                    .strokeBorder(
                      Color.white.opacity(selected ? 0.95 : 0.2), lineWidth: selected ? 2 : 1)
                )
                .shadow(color: selected ? swatch.opacity(0.55) : .clear, radius: 6)
                .padding(2)
            }
            .accessibilityLabel(tint.rawValue)
          }
          Spacer()
        }
        if let spaceError { Text(spaceError).foregroundStyle(.red).font(.callout) }
      }
    case .keychain:
      Text(
        SettingsL10n.format(
          "%@ uses macOS Keychain to protect saved website passwords. macOS may ask for Keychain access when a saved password is needed. You can manage passwords in Settings later.",
          .string(FirstRunBrand.name))
      )
      .font(.body)
      .foregroundStyle(.secondary)
      .lineSpacing(3)
    case .ready:
      Text(
        SettingsL10n.string(
          "Your browser is ready. You can revisit import, default browser, and Spaces anytime.")
      )
      .font(.body)
      .foregroundStyle(.secondary)
      .lineSpacing(3)
    }
  }

  private var installationGuidance: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(
        SettingsL10n.format("Finish installing %@", .string(FirstRunBrand.name)),
        systemImage: "folder"
      )
      .font(.headline)
      Text(
        SettingsL10n.format(
          "Drag %@ to Applications, then open it there. Your setup will resume on the next launch.",
          .string(FirstRunBrand.name))
      )
      .foregroundStyle(.secondary)
      Button(SettingsL10n.string("Show Applications Folder")) {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
      }
      .buttonStyle(.bordered)
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      activeAccent.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(activeAccent.opacity(0.18), lineWidth: 1)
    )
  }

  private var footer: some View {
    HStack(spacing: 10) {
      HitMarginButton(margin: Self.skipHitMargin, action: onFinish) {
        Text(SettingsL10n.string("Skip Setup"))
      }
      .font(.callout)
      .foregroundStyle(.secondary)
      Spacer()
      if step != .welcome {
        Button(SettingsL10n.string("Back")) {
          if let previous = FirstRunStep(rawValue: step.rawValue - 1) { step = previous }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
      }
      Button(SettingsL10n.string(step == .ready ? "Start Browsing" : "Continue")) {
        advance()
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      .keyboardShortcut(.defaultAction)
    }
  }

  private func advance() {
    if step == .ready {
      onFinish()
      return
    }
    if step == .space && !saveSpaceName() { return }
    if let next = FirstRunStep(rawValue: step.rawValue + 1) { step = next }
  }

  private func saveSpaceName() -> Bool {
    let name = spaceName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return true }
    let space = store.session.selectedSpace
    if !store.updateSpace(
      space.id, name: name, tint: spaceTint, customRGB: nil, symbol: space.symbol)
    {
      spaceError = SettingsL10n.string("This Space could not be saved. Check its name and Profile.")
      return false
    } else {
      spaceError = nil
      return true
    }
  }

  private func setDefault() {
    Task {
      do {
        try await DefaultBrowserService.makeDefault()
        defaultError = nil
      } catch {
        defaultError = Self.defaultBrowserFailure()
      }
      refreshDefaultStatus()
    }
  }

  private func refreshDefaultStatus() {
    defaultStatus = DefaultBrowserService.isDefault()
    if defaultStatus { defaultError = nil }
  }
}

/// Setup can open behind another app. The click that activates it also presses the button.
private final class FirstRunHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class FirstRunSetupWindow: NSObject, NSWindowDelegate {
  let window: NSWindow
  var onClose: (() -> Void)?
  private let marker: URL

  init(store: BrowserStore, marker: URL, location: FirstRunLocation) {
    self.marker = marker
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: NSSize(width: 760, height: 500)),
      styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init()
    NativeWindowPlacement.configure(window, as: .auxiliary)
    window.title = SettingsL10n.format("Welcome to %@", .string(FirstRunBrand.name))
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovableByWindowBackground = true
    window.backgroundColor = .clear
    window.isReleasedWhenClosed = false
    window.contentView = FirstRunHostingView(
      rootView: FirstRunSetupView(store: store, location: location) { [weak self] in
        self?.finish()
      }.settingsLocalization())
    window.delegate = self
  }

  func show() {
    window.center()
    window.makeKeyAndOrderFront(nil)
  }

  private func finish() {
    do {
      try FirstRunState.complete(marker)
      window.close()
    } catch {
      NSSound.beep()
    }
  }

  func windowWillClose(_ notification: Notification) {
    onClose?()
  }
}
