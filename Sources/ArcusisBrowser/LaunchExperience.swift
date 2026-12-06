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
  private var backdropWindows: [NSWindow] = []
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
    for backdrop in backdropWindows {
      backdrop.orderOut(nil)
    }
    backdropWindows.removeAll()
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
    let mouseLocation = NSEvent.mouseLocation
    let targetScreen =
      NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
      ?? NSScreen.main
      ?? NSScreen.screens.first
    let visibleFrame =
      targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let stageInset: CGFloat = 18
    let stageFrame = visibleFrame.insetBy(dx: stageInset, dy: stageInset)

    if NSApp.activationPolicy() == .regular {
      NSApp.activate(ignoringOtherApps: true)
    }

    let window = NSWindow(
      contentRect: stageFrame,
      styleMask: [.borderless],
      backing: .buffered,
      defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = reduceMotion
    window.level = .floating
    window.collectionBehavior = [.transient]
    window.isReleasedWhenClosed = false
    window.alphaValue = 1

    let view = GatewayLaunchStageView(
      reduceMotion: reduceMotion,
      onWindowRevealed: { [weak window] in
        guard let window else { return }
        window.hasShadow = true
        window.invalidateShadow()
      },
      onSkip: { [weak self] in
        self?.revealAndFadeOut(duration: 0.42)
      })
    window.contentView = NSHostingView(rootView: view)
    window.setFrame(stageFrame, display: false)
    window.makeKeyAndOrderFront(nil)
    splashWindow = window

    if !reduceMotion {
      let screens = NSScreen.screens.isEmpty ? [targetScreen].compactMap { $0 } : NSScreen.screens
      var backdrops: [NSWindow] = []
      for screen in screens {
        let screenRect = screen.frame
        let topMenuBarHeight = max(0, screenRect.maxY - screen.visibleFrame.maxY)
        let backdropRect = NSRect(
          x: screenRect.origin.x,
          y: screenRect.origin.y,
          width: screenRect.width,
          height: max(0, screenRect.height - topMenuBarHeight))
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
        backdrop.collectionBehavior = [.transient]
        backdrop.isReleasedWhenClosed = false
        backdrop.alphaValue = 0
        backdrop.order(.below, relativeTo: window.windowNumber)
        backdrops.append(backdrop)
      }
      backdropWindows = backdrops

      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.95
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        for backdrop in backdrops {
          backdrop.animator().alphaValue = 0.88
        }
      }
    }

    dismissTask = Task { @MainActor [weak self] in
      if reduceMotion {
        try? await Task.sleep(for: .milliseconds(2000))
        guard let self, !Task.isCancelled else { return }
        self.flushPendingReveal()
        try? await Task.sleep(for: .milliseconds(160))
        guard !Task.isCancelled else { return }
        self.fadeOutSplash(duration: 0.30)
        return
      }
      // Linger serenely on the full-screen silk canvas + staggered headline before lifting the veil.
      try? await Task.sleep(for: .milliseconds(6400))
      guard let self, !Task.isCancelled else { return }
      self.liftBackdrop(duration: 0.90)
      try? await Task.sleep(for: .milliseconds(720))
      guard !Task.isCancelled else { return }
      self.flushPendingReveal()
      try? await Task.sleep(for: .milliseconds(280))
      guard !Task.isCancelled else { return }
      self.fadeOutSplash(duration: 0.78)
    }
  }

  private func liftBackdrop(duration: TimeInterval) {
    let backdrops = backdropWindows
    guard !backdrops.isEmpty else { return }
    NSAnimationContext.runAnimationGroup(
      { context in
        context.duration = duration
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        for backdrop in backdrops {
          backdrop.animator().alphaValue = 0
        }
      },
      completionHandler: { [weak self] in
        Task { @MainActor in
          for backdrop in backdrops {
            backdrop.orderOut(nil)
          }
          self?.backdropWindows.removeAll { candidate in
            backdrops.contains { $0 === candidate }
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
    GeometryReader { geometry in
      let maxDimension = max(geometry.size.width, geometry.size.height)
      TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
        let elapsed = max(0, timeline.date.timeIntervalSince(startedAt))
        ZStack {
          // Living silk-gradient full-screen canvas revealed as the orb floods the display.
          silkGradientCanvas(elapsed: elapsed, size: geometry.size)
            .opacity(surfaceRevealed ? 1.0 : 0.0)

          // Translucent organic 3D-like orb that floats over the dimmed desktop, then
          // expands seamlessly across the entire screen.
          if !reduceMotion {
            livingOrb(elapsed: elapsed, expandSize: maxDimension * 1.9)
              .opacity(surfaceRevealed ? 0.0 : (orbVisible ? 1.0 : 0.0))
          }

          // Crisp Shaar lockup + staggered character-by-character spring headline.
          headlineLockup
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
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
    }
    .onAppear { runChoreography() }
  }

  @ViewBuilder
  private func livingOrb(elapsed: Double, expandSize: CGFloat) -> some View {
    let orbSize: CGFloat = orbExpanded ? expandSize : (orbSwollen ? 290 : (orbVisible ? 124 : 44))
    let wobble: CGFloat = orbExpanded ? 0.22 : 1.0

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
  private func silkGradientCanvas(elapsed: Double, size: CGSize) -> some View {
    let t = reduceMotion ? 0.0 : elapsed
    let scale = max(1.0, max(size.width / 960.0, size.height / 620.0))
    ZStack {
      LinearGradient(
        colors: [
          Self.deepJade,
          Self.tealMist,
          Self.emerald,
        ],
        startPoint: UnitPoint(x: 0.15 + 0.12 * sin(t * 0.45), y: 0.0),
        endPoint: UnitPoint(x: 0.85 - 0.12 * cos(t * 0.38), y: 1.0))

      // Flowing luminous silk ribbons scaled to fill the entire display smoothly.
      Ellipse()
        .fill(
          RadialGradient(
            colors: [Self.pearl.opacity(0.85), Self.mint.opacity(0.55), .clear],
            center: .center, startRadius: 20 * scale, endRadius: 360 * scale)
        )
        .frame(width: 780 * scale, height: 460 * scale)
        .rotationEffect(.degrees(-14 + 8 * sin(t * 0.42)))
        .offset(
          x: (-150 + CGFloat(sin(t * 0.55)) * 140) * scale,
          y: (-110 + CGFloat(cos(t * 0.48)) * 85) * scale
        )
        .blur(radius: 64)

      Ellipse()
        .fill(
          RadialGradient(
            colors: [Self.seafoam.opacity(0.88), Self.emerald.opacity(0.45), .clear],
            center: .center, startRadius: 24 * scale, endRadius: 400 * scale)
        )
        .frame(width: 820 * scale, height: 520 * scale)
        .rotationEffect(.degrees(18 + 10 * cos(t * 0.36)))
        .offset(
          x: (200 + CGFloat(cos(t * 0.44)) * 120) * scale,
          y: (125 + CGFloat(sin(t * 0.52)) * 90) * scale
        )
        .blur(radius: 72)

      Ellipse()
        .fill(
          RadialGradient(
            colors: [Self.pearl.opacity(0.58), .clear],
            center: .center, startRadius: 10 * scale, endRadius: 280 * scale)
        )
        .frame(width: 560 * scale, height: 350 * scale)
        .offset(
          x: CGFloat(sin(t * 0.62 + 1.1)) * 200 * scale,
          y: (40 + CGFloat(cos(t * 0.50 + 0.7)) * 100) * scale
        )
        .blur(radius: 56)
        .blendMode(.plusLighter)

      // Subtle center scrim to keep white typography effortlessly legible.
      RadialGradient(
        colors: [
          Self.deepJade.opacity(0.30),
          Self.deepJade.opacity(0.08),
          .clear,
        ],
        center: .center, startRadius: 50 * scale, endRadius: 460 * scale)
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
    withAnimation(.spring(response: 0.78, dampingFraction: 0.80)) {
      orbVisible = true
    }
    Task { @MainActor in
      // Beat 2: Orb breathes and swells smoothly across ~2.4 seconds.
      try? await Task.sleep(for: .milliseconds(550))
      withAnimation(.easeInOut(duration: 2.35)) {
        orbSwollen = true
      }
      // Beat 3: Orb expands past the full-screen bounds to flood the display.
      try? await Task.sleep(for: .milliseconds(2350))
      withAnimation(.timingCurve(0.20, 0.86, 0.24, 1.0, duration: 0.92)) {
        orbExpanded = true
      }
      try? await Task.sleep(for: .milliseconds(340))
      onWindowRevealed?()
      withAnimation(.easeOut(duration: 0.62)) {
        surfaceRevealed = true
      }
      // Beat 4: Staggered per-character spring typography sweeps across the full canvas.
      try? await Task.sleep(for: .milliseconds(360))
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
