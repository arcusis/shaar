// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import SwiftUI

/// Orchestrates Shaar's cinematic Gateway launch reveal and rotating ambient launch audio.
/// Defers showing the browser windows until the camera flies through the open Gateway.
@MainActor
final class LaunchExperience {
  static let shared = LaunchExperience()

  private static let soundNames = [
    "Emerald_Aperture",
    "Luminous_Threshold",
    "The_Gentle_Aperture",
    "The_Glass_Terrace",
  ]
  private static let soundEnabledKey = "launchSoundEnabled"
  private static let soundIndexKey = "launchSoundRotationIndex"

  private var audioPlayer: AVAudioPlayer?
  private var backdropWindow: NSWindow?
  private var splashWindow: NSWindow?
  private var dismissTask: Task<Void, Never>?
  private var pendingReveal: (() -> Void)?

  private init() {}

  var isPresenting: Bool { splashWindow != nil }

  static var isSoundEnabled: Bool {
    if UserDefaults.standard.object(forKey: soundEnabledKey) == nil { return true }
    return UserDefaults.standard.bool(forKey: soundEnabledKey)
  }

  func present() {
    guard splashWindow == nil else { return }
    playNextLaunchSound()
    showGatewaySplash()
  }

  /// Registers the workspace window reveal to run right as the Gateway opens.
  /// If no launch splash is active, runs immediately.
  func deferReveal(_ action: @escaping () -> Void) {
    guard isPresenting else {
      action()
      return
    }
    let previous = pendingReveal
    pendingReveal = {
      previous?()
      action()
    }
  }

  func dismissImmediately() {
    dismissTask?.cancel()
    dismissTask = nil
    flushPendingReveal()
    splashWindow?.orderOut(nil)
    splashWindow = nil
    backdropWindow?.orderOut(nil)
    backdropWindow = nil
    audioPlayer?.setVolume(0, fadeDuration: 0.35)
  }

  private func flushPendingReveal() {
    guard let reveal = pendingReveal else { return }
    pendingReveal = nil
    reveal()
  }

  private func playNextLaunchSound() {
    guard Self.isSoundEnabled else { return }
    let index = UserDefaults.standard.integer(forKey: Self.soundIndexKey)
    let chosen = Self.soundNames[abs(index) % Self.soundNames.count]
    UserDefaults.standard.set((index + 1) % Self.soundNames.count, forKey: Self.soundIndexKey)

    guard let url = Self.audioURL(named: chosen) else { return }
    do {
      let player = try AVAudioPlayer(contentsOf: url)
      player.volume = 0.72
      player.prepareToPlay()
      player.play()
      audioPlayer = player
    } catch {
      audioPlayer = nil
    }
  }

  private func fadeOutAudio(duration: TimeInterval) {
    guard let player = audioPlayer else { return }
    player.setVolume(0, fadeDuration: duration)
    let delay = Int((duration + 0.08) * 1000)
    Task { @MainActor [weak self, weak player] in
      try? await Task.sleep(for: .milliseconds(delay))
      guard let player, self?.audioPlayer === player else { return }
      player.stop()
      self?.audioPlayer = nil
    }
  }

  private static func audioURL(named name: String) -> URL? {
    if let bundled = Bundle.main.url(
      forResource: name, withExtension: "m4a", subdirectory: "Audio")
    {
      return bundled
    }
    let devURL = URL(filePath: "Resources/Audio/\(name).m4a")
    return FileManager.default.fileExists(atPath: devURL.path) ? devURL : nil
  }

  private func showGatewaySplash() {
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let screenRect = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let visibleRect = NSScreen.main?.visibleFrame ?? screenRect
    let topMenuBarHeight = max(0, screenRect.maxY - visibleRect.maxY)
    let backdropRect = NSRect(
      x: screenRect.origin.x,
      y: screenRect.origin.y,
      width: screenRect.width,
      height: max(0, screenRect.height - topMenuBarHeight))
    let stageSize = NSSize(width: 960, height: 620)

    if !reduceMotion {
      let backdrop = NSWindow(
        contentRect: backdropRect,
        styleMask: [.borderless],
        backing: .buffered,
        defer: false)
      backdrop.isOpaque = false
      backdrop.backgroundColor = NSColor.black
      backdrop.hasShadow = false
      backdrop.ignoresMouseEvents = true
      backdrop.level = .floating
      backdrop.hidesOnDeactivate = true
      backdrop.collectionBehavior = [.transient]
      backdrop.isReleasedWhenClosed = false
      backdrop.alphaValue = 0
      backdrop.orderFront(nil)
      backdropWindow = backdrop

      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.85
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        backdrop.animator().alphaValue = 0.86
      }
    }

    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: stageSize),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = reduceMotion
    window.level = .floating
    window.hidesOnDeactivate = true
    window.collectionBehavior = [.transient]
    window.isReleasedWhenClosed = false
    window.alphaValue = 0

    let view = GatewayLaunchStageView(
      reduceMotion: reduceMotion,
      onWindowRevealed: { [weak window] in
        guard let window else { return }
        window.hasShadow = true
        window.invalidateShadow()
      },
      onSkip: { [weak self] in
        self?.revealAndFadeOut(duration: 0.36)
      })
    window.contentView = NSHostingView(rootView: view)
    window.center()
    window.makeKeyAndOrderFront(nil)
    splashWindow = window

    NSAnimationContext.runAnimationGroup { context in
      context.duration = reduceMotion ? 0.18 : 0.32
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      window.animator().alphaValue = 1
    }

    dismissTask = Task { @MainActor [weak self] in
      if reduceMotion {
        try? await Task.sleep(for: .milliseconds(1600))
        guard let self, !Task.isCancelled else { return }
        self.flushPendingReveal()
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        self.fadeOutSplash(duration: 0.24)
        return
      }
      // Lift the desktop veil once the window & staggered typography have settled.
      try? await Task.sleep(for: .milliseconds(4350))
      guard let self, !Task.isCancelled else { return }
      self.liftBackdrop(duration: 0.75)
      try? await Task.sleep(for: .milliseconds(650))
      guard !Task.isCancelled else { return }
      self.flushPendingReveal()
      try? await Task.sleep(for: .milliseconds(240))
      guard !Task.isCancelled else { return }
      self.fadeOutSplash(duration: 0.65)
    }
  }

  private func liftBackdrop(duration: TimeInterval) {
    guard let backdrop = backdropWindow else { return }
    NSAnimationContext.runAnimationGroup(
      { context in
        context.duration = duration
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        backdrop.animator().alphaValue = 0
      },
      completionHandler: { [weak self, weak backdrop] in
        Task { @MainActor in
          backdrop?.orderOut(nil)
          if self?.backdropWindow === backdrop {
            self?.backdropWindow = nil
          }
        }
      })
  }

  private func revealAndFadeOut(duration: TimeInterval) {
    flushPendingReveal()
    fadeOutSplash(duration: duration)
  }

  private func fadeOutSplash(duration: TimeInterval) {
    dismissTask?.cancel()
    dismissTask = nil
    liftBackdrop(duration: min(0.4, duration))
    guard let current = splashWindow else { return }
    fadeOutAudio(duration: max(0.35, duration))
    NSAnimationContext.runAnimationGroup(
      { context in
        context.duration = duration
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        current.animator().alphaValue = 0
      },
      completionHandler: { [weak self] in
        Task { @MainActor in
          self?.splashWindow?.orderOut(nil)
          self?.splashWindow = nil
          self?.flushPendingReveal()
        }
      })
  }
}

/// Architectural portal arch echoing the doorway silhouette inside Shaar's icon.
struct GatewayArchShape: Shape {
  func path(in rect: CGRect) -> Path {
    let radius = rect.width * 0.5
    let archCenterY = rect.minY + radius
    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX, y: archCenterY))
    path.addArc(
      center: CGPoint(x: rect.midX, y: archCenterY),
      radius: radius,
      startAngle: .degrees(180),
      endAngle: .degrees(0),
      clockwise: false)
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
    return path
  }
}

/// Smooth, organically undulating polar blob used for the living launch orb.
struct OrganicOrbShape: Shape {
  var phase: Double
  var wobble: CGFloat

  var animatableData: AnimatablePair<Double, CGFloat> {
    get { AnimatablePair(phase, wobble) }
    set {
      phase = newValue.first
      wobble = newValue.second
    }
  }

  func path(in rect: CGRect) -> Path {
    let center = CGPoint(x: rect.midX, y: rect.midY)
    let baseRadius = min(rect.width, rect.height) * 0.46
    let count = 12
    var points: [CGPoint] = []
    points.reserveCapacity(count)

    for index in 0..<count {
      let angle = (Double(index) / Double(count)) * .pi * 2.0
      let wave1 = sin(angle * 3.0 + phase * 1.85) * 0.075
      let wave2 = cos(angle * 4.0 - phase * 1.35) * 0.055
      let wave3 = sin(angle * 2.0 + phase * 2.35) * 0.045
      let radius = baseRadius * (1.0 + wobble * CGFloat(wave1 + wave2 + wave3))
      points.append(
        CGPoint(
          x: center.x + CGFloat(cos(angle)) * radius,
          y: center.y + CGFloat(sin(angle)) * radius))
    }

    var path = Path()
    guard points.count == count else { return path }
    let tension: CGFloat = 1.0 / 6.0
    path.move(to: points[0])
    for index in 0..<count {
      let p0 = points[(index - 1 + count) % count]
      let p1 = points[index]
      let p2 = points[(index + 1) % count]
      let p3 = points[(index + 2) % count]
      let cp1 = CGPoint(
        x: p1.x + (p2.x - p0.x) * tension,
        y: p1.y + (p2.y - p0.y) * tension)
      let cp2 = CGPoint(
        x: p2.x - (p3.x - p1.x) * tension,
        y: p2.y - (p3.y - p1.y) * tension)
      path.addCurve(to: p2, control1: cp1, control2: cp2)
    }
    path.closeSubpath()
    return path
  }
}

struct GatewayLaunchStageView: View {
  let reduceMotion: Bool
  var onWindowRevealed: (() -> Void)?
  let onSkip: () -> Void

  @State private var startedAt = Date()
  @State private var orbVisible = false
  @State private var orbSwollen = false
  @State private var orbExpanded = false
  @State private var surfaceRevealed = false
  @State private var textRevealed = false

  private static let cornerRadius: CGFloat = 18
  private static let emerald = Color(red: 0.14, green: 0.78, blue: 0.52)
  private static let mint = Color(red: 0.56, green: 0.98, blue: 0.78)
  private static let seafoam = Color(red: 0.34, green: 0.89, blue: 0.74)
  private static let pearl = Color(red: 0.92, green: 0.99, blue: 0.95)
  private static let deepJade = Color(red: 0.05, green: 0.34, blue: 0.27)
  private static let tealMist = Color(red: 0.12, green: 0.58, blue: 0.56)

  private static var icon: NSImage {
    let bundled = Bundle.main.url(forResource: "Shaar", withExtension: "icns")
    let preview = URL(filePath: "Resources/Branding/Shaar.icns")
    return NSImage(contentsOf: bundled ?? preview) ?? NSImage()
  }

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
      let elapsed = max(0, timeline.date.timeIntervalSince(startedAt))
      ZStack {
        // Living silk-gradient window surface revealed as the orb floods the frame.
        silkGradientCanvas(elapsed: elapsed)
          .opacity(surfaceRevealed ? 1.0 : 0.0)

        // Translucent organic 3D-like orb that floats over the dimmed desktop, then
        // expands cleanly past the rounded-rect bounds to birth the window.
        if !reduceMotion {
          livingOrb(elapsed: elapsed)
            .opacity(surfaceRevealed ? 0.0 : (orbVisible ? 1.0 : 0.0))
        }

        // Crisp Shaar lockup + staggered character-by-character spring headline.
        headlineLockup
      }
      .frame(width: 960, height: 620)
      .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
          .strokeBorder(
            LinearGradient(
              colors: [
                Color.white.opacity(surfaceRevealed ? 0.42 : 0.0),
                Self.mint.opacity(surfaceRevealed ? 0.22 : 0.0),
                Color.white.opacity(surfaceRevealed ? 0.08 : 0.0),
              ],
              startPoint: .topLeading, endPoint: .bottomTrailing),
            lineWidth: 1)
      )
      .contentShape(Rectangle())
      .onTapGesture { onSkip() }
    }
    .onAppear { runChoreography() }
  }

  @ViewBuilder
  private func livingOrb(elapsed: Double) -> some View {
    let orbSize: CGFloat = orbExpanded ? 1480 : (orbSwollen ? 236 : (orbVisible ? 112 : 44))
    let wobble: CGFloat = orbExpanded ? 0.25 : 1.0

    ZStack {
      // Soft ambient halo around the floating orb.
      OrganicOrbShape(phase: elapsed, wobble: wobble)
        .fill(
          RadialGradient(
            colors: [
              Self.mint.opacity(0.45),
              Self.emerald.opacity(0.20),
              .clear,
            ],
            center: .center, startRadius: 10, endRadius: orbSize * 0.58)
        )
        .frame(width: orbSize * 1.25, height: orbSize * 1.25)
        .blur(radius: orbExpanded ? 44 : 26)

      // Outer translucent liquid-glass volume.
      OrganicOrbShape(phase: elapsed, wobble: wobble)
        .fill(
          LinearGradient(
            colors: [
              Self.pearl.opacity(0.92),
              Self.mint.opacity(0.88),
              Self.emerald.opacity(0.90),
              Self.tealMist.opacity(0.92),
            ],
            startPoint: UnitPoint(
              x: 0.22 + 0.12 * sin(elapsed * 0.9),
              y: 0.14 + 0.10 * cos(elapsed * 0.7)),
            endPoint: UnitPoint(
              x: 0.82 - 0.10 * cos(elapsed * 0.8),
              y: 0.90 - 0.08 * sin(elapsed * 0.6)))
        )
        .frame(width: orbSize, height: orbSize)

      // Inner subsurface caustic layer for dimensional depth.
      OrganicOrbShape(phase: elapsed * 1.25 + 1.4, wobble: wobble * 1.15)
        .fill(
          RadialGradient(
            colors: [
              Self.pearl.opacity(0.75),
              Self.seafoam.opacity(0.42),
              Self.deepJade.opacity(0.28),
            ],
            center: UnitPoint(
              x: 0.36 + 0.10 * cos(elapsed * 1.1),
              y: 0.30 + 0.10 * sin(elapsed * 0.9)),
            startRadius: 4,
            endRadius: orbSize * 0.42)
        )
        .frame(width: orbSize * 0.82, height: orbSize * 0.82)
        .blur(radius: orbExpanded ? 24 : 10)
        .blendMode(.plusLighter)

      // Specular glass highlight & luminous rim stroke.
      OrganicOrbShape(phase: elapsed, wobble: wobble)
        .stroke(
          LinearGradient(
            colors: [
              Color.white.opacity(0.88),
              Self.mint.opacity(0.50),
              Color.white.opacity(0.18),
              Self.pearl.opacity(0.65),
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing),
          lineWidth: orbExpanded ? 4 : 2.2
        )
        .frame(width: orbSize, height: orbSize)
    }
    .shadow(color: Self.emerald.opacity(0.38), radius: orbExpanded ? 0 : 28)
  }

  @ViewBuilder
  private func silkGradientCanvas(elapsed: Double) -> some View {
    let t = reduceMotion ? 0.0 : elapsed
    ZStack {
      LinearGradient(
        colors: [
          Self.deepJade,
          Self.tealMist,
          Self.emerald,
        ],
        startPoint: UnitPoint(x: 0.15 + 0.12 * sin(t * 0.45), y: 0.0),
        endPoint: UnitPoint(x: 0.85 - 0.12 * cos(t * 0.38), y: 1.0))

      // Flowing luminous silk ribbons inspired by Arc/Dia's moving gradient backdrop.
      Ellipse()
        .fill(
          RadialGradient(
            colors: [Self.pearl.opacity(0.85), Self.mint.opacity(0.55), .clear],
            center: .center, startRadius: 20, endRadius: 340)
        )
        .frame(width: 720, height: 420)
        .rotationEffect(.degrees(-14 + 8 * sin(t * 0.42)))
        .offset(
          x: -140 + CGFloat(sin(t * 0.55)) * 120,
          y: -110 + CGFloat(cos(t * 0.48)) * 75
        )
        .blur(radius: 56)

      Ellipse()
        .fill(
          RadialGradient(
            colors: [Self.seafoam.opacity(0.88), Self.emerald.opacity(0.45), .clear],
            center: .center, startRadius: 24, endRadius: 380)
        )
        .frame(width: 760, height: 480)
        .rotationEffect(.degrees(18 + 10 * cos(t * 0.36)))
        .offset(
          x: 190 + CGFloat(cos(t * 0.44)) * 110,
          y: 120 + CGFloat(sin(t * 0.52)) * 80
        )
        .blur(radius: 64)

      Ellipse()
        .fill(
          RadialGradient(
            colors: [Self.pearl.opacity(0.58), .clear],
            center: .center, startRadius: 10, endRadius: 260)
        )
        .frame(width: 520, height: 320)
        .offset(
          x: CGFloat(sin(t * 0.62 + 1.1)) * 180,
          y: 40 + CGFloat(cos(t * 0.50 + 0.7)) * 90
        )
        .blur(radius: 48)
        .blendMode(.plusLighter)

      // Subtle center scrim to keep white typography effortlessly legible.
      RadialGradient(
        colors: [
          Self.deepJade.opacity(0.28),
          Self.deepJade.opacity(0.08),
          .clear,
        ],
        center: .center, startRadius: 40, endRadius: 420)
    }
  }

  private var headlineLockup: some View {
    VStack(spacing: 16) {
      HStack(spacing: 12) {
        Image(nsImage: Self.icon)
          .resizable()
          .interpolation(.high)
          .frame(width: 44, height: 44)
          .shadow(color: Color.black.opacity(0.25), radius: 12, y: 6)
        Text(verbatim: "שער")
          .font(.system(size: 32, weight: .semibold, design: .rounded))
          .foregroundStyle(.white.opacity(0.95))
      }
      .opacity(textRevealed ? 1.0 : 0.0)
      .scaleEffect(textRevealed ? 1.0 : 0.88)
      .blur(radius: textRevealed ? 0 : 8)
      .animation(
        reduceMotion ? nil : .spring(response: 0.65, dampingFraction: 0.82),
        value: textRevealed)

      StaggeredLaunchText(
        text: SettingsL10n.string("A gateway to your web."),
        revealed: textRevealed,
        reduceMotion: reduceMotion)
    }
    .shadow(color: Self.deepJade.opacity(0.32), radius: 18, y: 6)
  }

  private func runChoreography() {
    startedAt = Date()
    if reduceMotion {
      orbVisible = true
      orbSwollen = true
      orbExpanded = true
      surfaceRevealed = true
      textRevealed = true
      onWindowRevealed?()
      return
    }
    // Beat 1: Living orb materializes over the dimmed desktop.
    withAnimation(.spring(response: 0.62, dampingFraction: 0.78)) {
      orbVisible = true
    }
    Task { @MainActor in
      // Beat 2: Orb breathes and swells smoothly.
      try? await Task.sleep(for: .milliseconds(380))
      withAnimation(.easeInOut(duration: 1.65)) {
        orbSwollen = true
      }
      // Beat 3: Orb expands past the rounded window bounds to birth the window.
      try? await Task.sleep(for: .milliseconds(1620))
      withAnimation(.timingCurve(0.22, 0.88, 0.28, 1.0, duration: 0.68)) {
        orbExpanded = true
      }
      try? await Task.sleep(for: .milliseconds(260))
      onWindowRevealed?()
      withAnimation(.easeOut(duration: 0.48)) {
        surfaceRevealed = true
      }
      // Beat 4: Staggered per-character spring typography sweeps across the window.
      try? await Task.sleep(for: .milliseconds(260))
      textRevealed = true
    }
  }
}

/// Cascading character-by-character spring typography inspired by Arc/Dia's onboarding intro.
private struct StaggeredLaunchText: View {
  let text: String
  let revealed: Bool
  let reduceMotion: Bool

  private var characters: [(offset: Int, value: String)] {
    Array(text.enumerated()).map { ($0.offset, String($0.element)) }
  }

  var body: some View {
    HStack(spacing: 0) {
      ForEach(characters, id: \.offset) { item in
        Text(verbatim: item.value)
          .font(.system(size: 42, weight: .bold, design: .rounded))
          .foregroundStyle(.white)
          .opacity(revealed ? 1.0 : 0.0)
          .blur(radius: revealed || reduceMotion ? 0 : 10)
          .offset(y: revealed || reduceMotion ? 0 : 16)
          .rotationEffect(.degrees(revealed || reduceMotion ? 0 : -6))
          .scaleEffect(revealed || reduceMotion ? 1.0 : 0.86)
          .animation(
            reduceMotion
              ? nil
              : .spring(response: 0.56, dampingFraction: 0.78)
                .delay(Double(item.offset) * 0.024),
            value: revealed)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(text)
  }
}
