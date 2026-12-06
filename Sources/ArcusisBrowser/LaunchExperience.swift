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
    let hosting = NSHostingView(rootView: view)
    hosting.sizingOptions = []
    hosting.frame = NSRect(origin: .zero, size: stageFrame.size)
    hosting.autoresizingMask = [.width, .height]
    window.contentView = hosting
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
      try? await Task.sleep(for: .milliseconds(8000))
      guard let self, !Task.isCancelled else { return }
      self.liftBackdrop(duration: 1.0)
      try? await Task.sleep(for: .milliseconds(820))
      guard !Task.isCancelled else { return }
      self.flushPendingReveal()
      try? await Task.sleep(for: .milliseconds(320))
      guard !Task.isCancelled else { return }
      self.fadeOutSplash(duration: 0.85)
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
  var previewElapsed: Double?
  var onWindowRevealed: (() -> Void)?
  let onSkip: () -> Void

  @State private var startedAt = Date()
  @State private var didNotifyWindowRevealed = false

  private static let cornerRadius: CGFloat = 20
  private static let emerald = Color(red: 0.14, green: 0.78, blue: 0.52)
  private static let mint = Color(red: 0.56, green: 0.98, blue: 0.78)
  private static let seafoam = Color(red: 0.34, green: 0.89, blue: 0.74)
  private static let pearl = Color(red: 0.94, green: 0.99, blue: 0.96)
  private static let deepJade = Color(red: 0.04, green: 0.30, blue: 0.24)
  private static let tealMist = Color(red: 0.10, green: 0.56, blue: 0.54)

  private static var icon: NSImage {
    let bundled = Bundle.main.url(forResource: "Shaar", withExtension: "icns")
    let preview = URL(filePath: "Resources/Branding/Shaar.icns")
    return NSImage(contentsOf: bundled ?? preview) ?? NSImage()
  }

  var body: some View {
    GeometryReader { geometry in
      let paused = reduceMotion || previewElapsed != nil
      TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: paused)) { timeline in
        let elapsed =
          previewElapsed
          ?? (reduceMotion ? 6.0 : max(0, timeline.date.timeIntervalSince(startedAt)))
        stageContent(elapsed: elapsed, size: geometry.size)
      }
    }
    .onAppear {
      startedAt = Date()
      if reduceMotion {
        notifyWindowRevealedOnce()
      } else if previewElapsed == nil {
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(3450))
          notifyWindowRevealedOnce()
        }
      }
    }
  }

  private func notifyWindowRevealedOnce() {
    guard !didNotifyWindowRevealed else { return }
    didNotifyWindowRevealed = true
    onWindowRevealed?()
  }

  private static func clamp01(_ value: Double) -> Double {
    min(1.0, max(0.0, value))
  }

  private static func easeOutCubic(_ t: Double) -> Double {
    let u = 1.0 - clamp01(t)
    return 1.0 - u * u * u
  }

  private static func easeInOutCubic(_ t: Double) -> Double {
    let x = clamp01(t)
    return x < 0.5 ? 4.0 * x * x * x : 1.0 - pow(-2.0 * x + 2.0, 3.0) / 2.0
  }

  private static func easeOutBack(_ t: Double) -> Double {
    let x = clamp01(t)
    let c1 = 1.45
    let c3 = c1 + 1.0
    return 1.0 + c3 * pow(x - 1.0, 3.0) + c1 * pow(x - 1.0, 2.0)
  }

  @ViewBuilder
  private func stageContent(elapsed: Double, size: CGSize) -> some View {
    let maxDimension = max(size.width, size.height)
    let expandScale = max(6.0, (maxDimension * 1.65) / 220.0)

    // Deterministic smooth timeline:
    // 0.0 -> 0.8s:  Orb materializes over dimmed desktop (scale 0.16 -> 0.62)
    // 0.8 -> 3.0s:  Orb breathes and swells organically (scale 0.62 -> 1.38)
    // 3.0 -> 4.05s: Orb surges outward to flood the full display (scale 1.38 -> expandScale)
    // 3.4 -> 4.25s: Living silk gradient cross-fades cleanly in as the orb fills the frame
    // 4.15 -> 8.0s: Shaar lockup + staggered per-character headline cascade and linger
    let appearT = Self.easeOutCubic(elapsed / 0.80)
    let swellT = Self.easeInOutCubic((elapsed - 0.80) / 2.20)
    let expandT = Self.easeInOutCubic((elapsed - 3.00) / 1.05)
    let surfaceOpacity = reduceMotion ? 1.0 : Self.easeOutCubic((elapsed - 3.35) / 0.85)
    let orbOpacity =
      reduceMotion
      ? 0.0
      : appearT * (1.0 - Self.easeOutCubic((elapsed - 3.70) / 0.55))
    let orbScale: CGFloat =
      CGFloat(0.16 + 0.46 * appearT + 0.76 * swellT) + CGFloat(expandT) * (expandScale - 1.38)
    let orbWobble: CGFloat = CGFloat(1.0 - 0.72 * expandT)

    ZStack {
      // Full-screen flowing silk-gradient canvas (pure GPU radial fills, locked 60fps).
      if surfaceOpacity > 0.001 {
        silkGradientCanvas(elapsed: elapsed)
          .opacity(surfaceOpacity)
      }

      // Living translucent organic orb drawn as crisp native vectors (zero pixelation at any scale).
      if orbOpacity > 0.001 {
        livingOrbCanvas(elapsed: elapsed, radius: 102 * orbScale, wobble: orbWobble)
          .opacity(orbOpacity)
      }

      // Shaar emblem + staggered character-by-character headline.
      headlineLockup(elapsed: elapsed)
    }
    .frame(width: size.width, height: size.height)
    .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        .strokeBorder(
          LinearGradient(
            colors: [
              Color.white.opacity(0.42 * surfaceOpacity),
              Self.mint.opacity(0.24 * surfaceOpacity),
              Color.white.opacity(0.08 * surfaceOpacity),
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing),
          lineWidth: 1)
    )
    .contentShape(Rectangle())
    .onTapGesture { onSkip() }
  }

  private func livingOrbCanvas(elapsed: Double, radius: CGFloat, wobble: CGFloat) -> some View {
    Canvas { context, size in
      let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
      let diameter = radius * 2.0
      let outerRect = CGRect(
        x: center.x - radius, y: center.y - radius, width: diameter, height: diameter)

      // Soft ambient emerald halo.
      let haloRadius = radius * 1.42
      context.fill(
        Path(
          ellipseIn: CGRect(
            x: center.x - haloRadius, y: center.y - haloRadius,
            width: haloRadius * 2.0, height: haloRadius * 2.0)),
        with: .radialGradient(
          Gradient(colors: [Self.mint.opacity(0.46), Self.emerald.opacity(0.16), .clear]),
          center: center,
          startRadius: radius * 0.18,
          endRadius: haloRadius))

      // Outer translucent liquid-glass volume (crisp vector at every scale).
      let outerPath = OrganicOrbShape(phase: elapsed, wobble: wobble).path(in: outerRect)
      context.fill(
        outerPath,
        with: .linearGradient(
          Gradient(colors: [
            Self.pearl.opacity(0.95),
            Self.mint.opacity(0.90),
            Self.emerald.opacity(0.92),
            Self.tealMist.opacity(0.94),
          ]),
          startPoint: CGPoint(
            x: outerRect.minX + diameter * (0.22 + 0.14 * sin(elapsed * 0.9)),
            y: outerRect.minY + diameter * (0.14 + 0.12 * cos(elapsed * 0.7))),
          endPoint: CGPoint(
            x: outerRect.minX + diameter * (0.82 - 0.12 * cos(elapsed * 0.8)),
            y: outerRect.minY + diameter * (0.90 - 0.10 * sin(elapsed * 0.6)))))

      // Inner subsurface caustic layer for dimensional 3D depth.
      let innerRadius = radius * 0.84
      let innerRect = CGRect(
        x: center.x - innerRadius, y: center.y - innerRadius,
        width: innerRadius * 2.0, height: innerRadius * 2.0)
      let innerPath = OrganicOrbShape(phase: elapsed * 1.25 + 1.4, wobble: wobble * 1.12)
        .path(in: innerRect)
      let causticCenter = CGPoint(
        x: innerRect.minX + innerRect.width * (0.34 + 0.10 * cos(elapsed * 1.1)),
        y: innerRect.minY + innerRect.height * (0.28 + 0.10 * sin(elapsed * 0.9)))
      context.drawLayer { layer in
        layer.blendMode = .plusLighter
        layer.fill(
          innerPath,
          with: .radialGradient(
            Gradient(colors: [
              Self.pearl.opacity(0.80),
              Self.seafoam.opacity(0.40),
              Self.deepJade.opacity(0.14),
            ]),
            center: causticCenter,
            startRadius: innerRadius * 0.06,
            endRadius: innerRadius * 0.96))
      }

      // Crisp specular glass rim.
      context.stroke(
        outerPath,
        with: .linearGradient(
          Gradient(colors: [
            Color.white.opacity(0.90),
            Self.mint.opacity(0.55),
            Color.white.opacity(0.16),
            Self.pearl.opacity(0.70),
          ]),
          startPoint: CGPoint(x: outerRect.minX, y: outerRect.minY),
          endPoint: CGPoint(x: outerRect.maxX, y: outerRect.maxY)),
        lineWidth: min(4.0, max(1.8, radius * 0.02)))
    }
  }

  private func silkGradientCanvas(elapsed: Double) -> some View {
    let t = reduceMotion ? 0.0 : elapsed
    return Canvas { context, size in
      let rect = CGRect(origin: .zero, size: size)
      let baseGradient = Gradient(colors: [Self.deepJade, Self.tealMist, Self.emerald])
      context.fill(
        Path(rect),
        with: .linearGradient(
          baseGradient,
          startPoint: CGPoint(x: size.width * (0.15 + 0.10 * sin(t * 0.42)), y: 0),
          endPoint: CGPoint(x: size.width * (0.85 - 0.10 * cos(t * 0.36)), y: size.height)))

      // Flowing luminous silk pools (pure radial gradients — silky 60fps without blur stalls).
      let pools: [(cx: Double, cy: Double, r: Double, colors: [Color])] = [
        (
          0.32 + 0.14 * sin(t * 0.52),
          0.28 + 0.10 * cos(t * 0.44),
          0.58,
          [Self.pearl.opacity(0.78), Self.mint.opacity(0.46), .clear]
        ),
        (
          0.74 + 0.12 * cos(t * 0.40),
          0.70 + 0.12 * sin(t * 0.48),
          0.64,
          [Self.seafoam.opacity(0.82), Self.emerald.opacity(0.40), .clear]
        ),
        (
          0.52 + 0.18 * sin(t * 0.60 + 1.2),
          0.50 + 0.14 * cos(t * 0.46 + 0.8),
          0.46,
          [Self.pearl.opacity(0.48), Self.mint.opacity(0.20), .clear]
        ),
        (
          0.18 + 0.08 * cos(t * 0.35),
          0.78 + 0.08 * sin(t * 0.38),
          0.48,
          [Self.deepJade.opacity(0.65), Self.tealMist.opacity(0.25), .clear]
        ),
      ]
      let maxDim = max(size.width, size.height)
      for pool in pools {
        let center = CGPoint(x: size.width * pool.cx, y: size.height * pool.cy)
        let radius = maxDim * pool.r
        let ellipseRect = CGRect(
          x: center.x - radius, y: center.y - radius,
          width: radius * 2, height: radius * 2)
        context.fill(
          Path(ellipseIn: ellipseRect),
          with: .radialGradient(
            Gradient(colors: pool.colors),
            center: center,
            startRadius: 0,
            endRadius: radius))
      }

      // Soft center contrast scrim so white typography stays effortlessly crisp.
      let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
      let scrimRadius = maxDim * 0.42
      context.fill(
        Path(
          ellipseIn: CGRect(
            x: center.x - scrimRadius, y: center.y - scrimRadius,
            width: scrimRadius * 2, height: scrimRadius * 2)),
        with: .radialGradient(
          Gradient(colors: [Self.deepJade.opacity(0.32), Self.deepJade.opacity(0.08), .clear]),
          center: center, startRadius: 0, endRadius: scrimRadius))
    }
  }

  @ViewBuilder
  private func headlineLockup(elapsed: Double) -> some View {
    let markT = reduceMotion ? 1.0 : Self.easeOutBack((elapsed - 3.95) / 0.65)
    let markOpacity = reduceMotion ? 1.0 : Self.easeOutCubic((elapsed - 3.95) / 0.50)

    VStack(spacing: 18) {
      HStack(spacing: 14) {
        Image(nsImage: Self.icon)
          .resizable()
          .interpolation(.high)
          .frame(width: 52, height: 52)
          .shadow(color: Color.black.opacity(0.24), radius: 12, y: 6)
        Text(verbatim: "שער")
          .font(.system(size: 38, weight: .semibold, design: .rounded))
          .foregroundStyle(.white.opacity(0.96))
      }
      .opacity(markOpacity)
      .scaleEffect(0.86 + 0.14 * markT)
      .offset(y: (1.0 - markT) * 14)

      StaggeredLaunchText(
        text: SettingsL10n.string("A gateway to your web."),
        elapsed: elapsed,
        startTime: 4.15,
        reduceMotion: reduceMotion)
    }
    .shadow(color: Self.deepJade.opacity(0.34), radius: 18, y: 6)
  }
}

/// Cascading character-by-character spring typography driven deterministically by elapsed time.
private struct StaggeredLaunchText: View {
  let text: String
  let elapsed: Double
  let startTime: Double
  let reduceMotion: Bool

  private var characters: [(offset: Int, value: String)] {
    Array(text.enumerated()).map { ($0.offset, String($0.element)) }
  }

  private static func easeOutBack(_ t: Double) -> Double {
    let x = min(1.0, max(0.0, t))
    let c1 = 1.45
    let c3 = c1 + 1.0
    return 1.0 + c3 * pow(x - 1.0, 3.0) + c1 * pow(x - 1.0, 2.0)
  }

  private static func easeOutCubic(_ t: Double) -> Double {
    let u = 1.0 - min(1.0, max(0.0, t))
    return 1.0 - u * u * u
  }

  var body: some View {
    HStack(spacing: 0) {
      ForEach(characters, id: \.offset) { item in
        let localT =
          reduceMotion
          ? 1.0 : (elapsed - (startTime + Double(item.offset) * 0.032)) / 0.55
        let progress = reduceMotion ? 1.0 : Self.easeOutBack(localT)
        let alpha = reduceMotion ? 1.0 : Self.easeOutCubic(localT * 1.2)
        Text(verbatim: item.value)
          .font(.system(size: 46, weight: .bold, design: .rounded))
          .foregroundStyle(.white)
          .opacity(alpha)
          .offset(y: (1.0 - progress) * 20)
          .rotationEffect(.degrees((1.0 - progress) * -7))
          .scaleEffect(0.84 + 0.16 * progress)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(text)
  }
}
