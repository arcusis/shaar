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
    let stageSize = NSSize(width: 960, height: 620)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: stageSize),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.level = .floating
    window.hidesOnDeactivate = true
    window.collectionBehavior = [.transient]
    window.isReleasedWhenClosed = false
    window.alphaValue = 0

    let view = GatewayLaunchStageView(
      reduceMotion: reduceMotion,
      onSkip: { [weak self] in
        self?.revealAndFadeOut(duration: 0.38)
      })
    window.contentView = NSHostingView(rootView: view)
    window.center()
    window.makeKeyAndOrderFront(nil)
    splashWindow = window

    NSAnimationContext.runAnimationGroup { context in
      context.duration = reduceMotion ? 0.18 : 0.36
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      window.animator().alphaValue = 1
    }

    dismissTask = Task { @MainActor [weak self] in
      // Hold the full cinematic 5-beat Gateway reveal before revealing onboarding/workspace.
      try? await Task.sleep(for: .milliseconds(reduceMotion ? 1600 : 5400))
      guard let self, !Task.isCancelled else { return }
      self.flushPendingReveal()
      try? await Task.sleep(for: .milliseconds(reduceMotion ? 120 : 280))
      guard !Task.isCancelled else { return }
      self.fadeOutSplash(duration: reduceMotion ? 0.24 : 0.85)
    }
  }

  private func revealAndFadeOut(duration: TimeInterval) {
    flushPendingReveal()
    fadeOutSplash(duration: duration)
  }

  private func fadeOutSplash(duration: TimeInterval) {
    dismissTask?.cancel()
    dismissTask = nil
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

struct GatewayLaunchStageView: View {
  let reduceMotion: Bool
  let onSkip: () -> Void

  @State private var startedAt = Date()
  @State private var ignited = false
  @State private var emblemVisible = false
  @State private var portalProgress: CGFloat = 0
  @State private var wordmarkVisible = false
  @State private var steppingThrough = false

  private static let emerald = Color(red: 0.14, green: 0.78, blue: 0.48)
  private static let mint = Color(red: 0.48, green: 0.98, blue: 0.74)
  private static let teal = Color(red: 0.08, green: 0.56, blue: 0.52)
  private static let deepForest = Color(red: 0.02, green: 0.13, blue: 0.09)
  private static let obsidian = Color(red: 0.012, green: 0.04, blue: 0.034)

  private static var icon: NSImage {
    let bundled = Bundle.main.url(forResource: "Shaar", withExtension: "icns")
    let preview = URL(filePath: "Resources/Branding/Shaar.icns")
    return NSImage(contentsOf: bundled ?? preview) ?? NSImage()
  }

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { timeline in
      let elapsed = max(0, timeline.date.timeIntervalSince(startedAt))
      ZStack {
        backgroundCanvas(elapsed: elapsed)
        floatingLightMotes(elapsed: elapsed)
        gatewayPortalLayers(elapsed: elapsed)
        centerLogoAndRings(elapsed: elapsed)
        wordmarkOverlay
      }
      .frame(width: 960, height: 620)
      .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 30, style: .continuous)
          .strokeBorder(
            LinearGradient(
              colors: [
                Color.white.opacity(0.30),
                Self.mint.opacity(0.22),
                Color.white.opacity(0.05),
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
  private func backgroundCanvas(elapsed: Double) -> some View {
    let driftX = reduceMotion ? 0.5 : 0.5 + 0.11 * sin(elapsed * 0.85)
    let driftY = reduceMotion ? 0.40 : 0.40 + 0.06 * cos(elapsed * 0.7)
    let counterX = reduceMotion ? 0.5 : 0.5 - 0.14 * cos(elapsed * 0.65)

    ZStack {
      RoundedRectangle(cornerRadius: 30, style: .continuous)
        .fill(.ultraThinMaterial)
      LinearGradient(
        colors: [Self.deepForest.opacity(0.94), Self.obsidian.opacity(0.97)],
        startPoint: .top, endPoint: .bottom)
      RadialGradient(
        colors: [
          Self.emerald.opacity(steppingThrough ? 0.68 : (ignited ? 0.40 : 0.08)),
          Self.emerald.opacity(0.12),
          .clear,
        ],
        center: UnitPoint(x: driftX, y: driftY),
        startRadius: 16,
        endRadius: steppingThrough ? 600 : 390)
      RadialGradient(
        colors: [
          Self.teal.opacity(ignited ? 0.24 : 0.0),
          .clear,
        ],
        center: UnitPoint(x: counterX, y: 0.62),
        startRadius: 20,
        endRadius: 360)
      // Luminous threshold floor light spilling forward from inside the Gateway.
      Ellipse()
        .fill(
          RadialGradient(
            colors: [
              Self.mint.opacity(portalProgress > 0.15 ? 0.34 : 0.0),
              Self.emerald.opacity(0.10),
              .clear,
            ],
            center: .center, startRadius: 8, endRadius: 260)
        )
        .frame(width: 520, height: 120)
        .offset(y: 174)
        .blur(radius: 20)
    }
  }

  @ViewBuilder
  private func floatingLightMotes(elapsed: Double) -> some View {
    if !reduceMotion {
      Canvas { context, size in
        let centerX = size.width * 0.5
        let baseY = size.height * 0.72
        for index in 0..<18 {
          let seed = Double(index)
          let speed = 0.14 + (seed.truncatingRemainder(dividingBy: 5) * 0.03)
          let progress = (elapsed * speed + seed * 0.19).truncatingRemainder(dividingBy: 1.0)
          let spread = sin(seed * 2.7 + elapsed * 0.6) * (65 + progress * 150)
          let x = centerX + spread
          let y = baseY - progress * 340
          let radius = 1.2 + (seed.truncatingRemainder(dividingBy: 3)) * 0.7
          let fade = sin(progress * .pi) * (ignited ? 0.55 : 0.0) * (steppingThrough ? 0.0 : 1.0)
          let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
          context.fill(Path(ellipseIn: rect), with: .color(Self.mint.opacity(fade)))
        }
      }
      .allowsHitTesting(false)
    }
  }

  @ViewBuilder
  private func gatewayPortalLayers(elapsed: Double) -> some View {
    let portalScale: CGFloat = steppingThrough ? 6.2 : 1.0
    let portalOpacity: Double = steppingThrough ? 0.0 : 1.0
    let shimmer = reduceMotion ? 0.0 : sin(elapsed * 2.1) * 0.12

    ZStack {
      // Five receding illuminated arches build a 3D Gateway corridor around the logo.
      ForEach(0..<5, id: \.self) { depth in
        let factor = CGFloat(depth)
        let width: CGFloat = 252 - factor * 30
        let height: CGFloat = 316 - factor * 34
        let layerOpacity = max(0.14, 0.90 - Double(depth) * 0.17) + shimmer
        let delayedProgress = max(0, min(1, portalProgress * 1.25 - factor * 0.07))

        GatewayArchShape()
          .trim(from: 0, to: delayedProgress)
          .stroke(
            LinearGradient(
              colors: [
                Self.emerald.opacity(0.12),
                Self.mint.opacity(layerOpacity),
                Color.white.opacity(depth == 0 ? 0.95 : 0.42),
                Self.mint.opacity(layerOpacity),
                Self.emerald.opacity(0.12),
              ],
              startPoint: .bottomLeading, endPoint: .topTrailing),
            style: StrokeStyle(
              lineWidth: depth == 0 ? 2.8 : max(1.0, 2.0 - factor * 0.25),
              lineCap: .round,
              lineJoin: .round)
          )
          .frame(width: width, height: height)
          .shadow(
            color: Self.emerald.opacity(depth == 0 ? 0.72 : 0.30),
            radius: depth == 0 ? 22 : 10
          )
          .scaleEffect(steppingThrough ? 1.0 + factor * 0.28 : 1.0)
          .offset(y: -18 + factor * 6)
      }

      // Warm inner doorway radiance that blooms before stepping through.
      GatewayArchShape()
        .fill(
          LinearGradient(
            colors: [
              Self.mint.opacity(steppingThrough ? 0.70 : (portalProgress > 0.35 ? 0.20 : 0.0)),
              Self.emerald.opacity(steppingThrough ? 0.36 : 0.05),
              .clear,
            ],
            startPoint: .top, endPoint: .bottom)
        )
        .frame(width: 242, height: 306)
        .offset(y: -18)
        .blur(radius: steppingThrough ? 28 : 14)
    }
    .scaleEffect(portalScale)
    .opacity(portalOpacity)
  }

  @ViewBuilder
  private func centerLogoAndRings(elapsed: Double) -> some View {
    let outerRotation = reduceMotion ? 0.0 : elapsed * 28.0
    let innerRotation = reduceMotion ? 0.0 : -elapsed * 19.0
    let logoScale: CGFloat = steppingThrough ? 2.8 : (emblemVisible ? 1.0 : 0.70)
    let logoOpacity: Double = steppingThrough ? 0.0 : (emblemVisible ? 1.0 : 0.0)

    ZStack {
      // Outer rotating emerald-mint aperture ring.
      Circle()
        .strokeBorder(
          AngularGradient(
            colors: [
              .clear,
              Self.emerald.opacity(0.24),
              Self.mint.opacity(0.86),
              Color.white.opacity(0.76),
              .clear,
            ],
            center: .center),
          lineWidth: 1.6
        )
        .frame(width: emblemVisible ? 158 : 96, height: emblemVisible ? 158 : 96)
        .rotationEffect(.degrees(outerRotation))
        .opacity(steppingThrough ? 0.0 : (emblemVisible ? 0.88 : 0.0))

      // Counter-rotating crystalline hairline ring.
      Circle()
        .strokeBorder(
          AngularGradient(
            colors: [
              .clear,
              Color.white.opacity(0.45),
              Self.mint.opacity(0.35),
              .clear,
            ],
            center: .center),
          lineWidth: 0.9
        )
        .frame(width: emblemVisible ? 132 : 84, height: emblemVisible ? 132 : 84)
        .rotationEffect(.degrees(innerRotation))
        .opacity(steppingThrough ? 0.0 : (emblemVisible ? 0.72 : 0.0))

      // Vertical threshold ignition beam.
      Capsule()
        .fill(
          LinearGradient(
            colors: [.clear, Self.mint.opacity(0.85), Color.white.opacity(0.9), .clear],
            startPoint: .top, endPoint: .bottom)
        )
        .frame(width: 2.2, height: ignited ? 230 : 20)
        .blur(radius: 2)
        .opacity(portalProgress > 0.35 ? 0.0 : (ignited ? 0.75 : 0.0))

      Image(nsImage: Self.icon)
        .resizable()
        .interpolation(.high)
        .frame(width: 104, height: 104)
        .shadow(color: Color.black.opacity(0.55), radius: 24, x: 0, y: 14)
        .shadow(color: Self.emerald.opacity(0.54), radius: 32, x: 0, y: 0)
    }
    .offset(y: -28)
    .scaleEffect(logoScale)
    .opacity(logoOpacity)
  }

  private var wordmarkOverlay: some View {
    VStack(spacing: 7) {
      Spacer()
      Text(verbatim: "שער")
        .font(.system(size: 38, weight: .semibold, design: .rounded))
        .tracking(wordmarkVisible ? 2.0 : 8.0)
        .foregroundStyle(
          LinearGradient(
            colors: [.white, Self.mint.opacity(0.90)],
            startPoint: .top, endPoint: .bottom))
      Text(SettingsL10n.string("A gateway to your web."))
        .font(.system(size: 15, weight: .regular))
        .tracking(0.4)
        .foregroundStyle(.white.opacity(0.78))
    }
    .padding(.bottom, 52)
    .opacity(steppingThrough ? 0.0 : (wordmarkVisible ? 1.0 : 0.0))
    .offset(y: wordmarkVisible ? 0 : 12)
  }

  private func runChoreography() {
    startedAt = Date()
    if reduceMotion {
      ignited = true
      emblemVisible = true
      portalProgress = 1.0
      wordmarkVisible = true
      return
    }
    // Beat 1: Threshold light ignites.
    withAnimation(.easeOut(duration: 0.65)) {
      ignited = true
    }
    Task { @MainActor in
      // Beat 2: Shaar emblem & twin aperture rings bloom.
      try? await Task.sleep(for: .milliseconds(360))
      withAnimation(.spring(response: 0.78, dampingFraction: 0.80)) {
        emblemVisible = true
      }
      // Beat 3: Five receding 3D Gateway arches draw into place.
      try? await Task.sleep(for: .milliseconds(580))
      withAnimation(.easeInOut(duration: 1.55)) {
        portalProgress = 1.0
      }
      // Beat 4: Wordmark glides into focus.
      try? await Task.sleep(for: .milliseconds(620))
      withAnimation(.spring(response: 0.76, dampingFraction: 0.86)) {
        wordmarkVisible = true
      }
      // Beat 5: Linger serenely at the open Gateway, then fly through into Shaar.
      try? await Task.sleep(for: .milliseconds(3450))
      withAnimation(.timingCurve(0.40, 0.0, 0.82, 0.16, duration: 0.96)) {
        steppingThrough = true
      }
    }
  }
}
