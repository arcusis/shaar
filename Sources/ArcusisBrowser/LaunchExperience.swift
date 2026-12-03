// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import SwiftUI

/// Orchestrates Shaar's cinematic Gateway launch reveal and rotating ambient launch audio.
/// Runs asynchronously without blocking Chromium or window restoration.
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

  private init() {}

  static var isSoundEnabled: Bool {
    if UserDefaults.standard.object(forKey: soundEnabledKey) == nil { return true }
    return UserDefaults.standard.bool(forKey: soundEnabledKey)
  }

  func present() {
    guard splashWindow == nil else { return }
    playNextLaunchSound()
    showGatewaySplash()
  }

  func dismissImmediately() {
    dismissTask?.cancel()
    dismissTask = nil
    splashWindow?.orderOut(nil)
    splashWindow = nil
    audioPlayer?.setVolume(0, fadeDuration: 0.35)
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

  private func duckAudioForWorkspace() {
    audioPlayer?.setVolume(0.32, fadeDuration: 1.8)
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
    let stageSize = NSSize(width: 880, height: 580)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: stageSize),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .transient]
    window.isReleasedWhenClosed = false
    window.alphaValue = 0

    let view = GatewayLaunchStageView(
      reduceMotion: reduceMotion,
      onSkip: { [weak self] in
        self?.fadeOutSplash(duration: 0.35)
      })
    window.contentView = NSHostingView(rootView: view)
    window.center()
    window.orderFront(nil)
    splashWindow = window

    NSAnimationContext.runAnimationGroup { context in
      context.duration = reduceMotion ? 0.16 : 0.28
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      window.animator().alphaValue = 1
    }

    dismissTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(reduceMotion ? 1100 : 3050))
      guard let self, !Task.isCancelled else { return }
      self.duckAudioForWorkspace()
      self.fadeOutSplash(duration: reduceMotion ? 0.22 : 0.62)
    }
  }

  private func fadeOutSplash(duration: TimeInterval) {
    dismissTask?.cancel()
    dismissTask = nil
    guard let current = splashWindow else { return }
    duckAudioForWorkspace()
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
        }
      })
  }
}

/// Architectural portal arch echoing the doorway silhouette inside Shaar's icon.
private struct GatewayArchShape: Shape {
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

private struct GatewayLaunchStageView: View {
  let reduceMotion: Bool
  let onSkip: () -> Void

  @State private var startedAt = Date()
  @State private var ignited = false
  @State private var portalProgress: CGFloat = 0
  @State private var wordmarkVisible = false
  @State private var steppingThrough = false

  private static let emerald = Color(red: 0.14, green: 0.78, blue: 0.48)
  private static let mint = Color(red: 0.46, green: 0.96, blue: 0.72)
  private static let deepForest = Color(red: 0.02, green: 0.13, blue: 0.09)
  private static let obsidian = Color(red: 0.015, green: 0.045, blue: 0.038)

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
        gatewayPortalLayers(elapsed: elapsed)
        centerLogoAndRings(elapsed: elapsed)
        wordmarkOverlay
      }
      .frame(width: 880, height: 580)
      .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 28, style: .continuous)
          .strokeBorder(
            LinearGradient(
              colors: [
                Color.white.opacity(0.28),
                Self.mint.opacity(0.18),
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
    let driftX = reduceMotion ? 0.5 : 0.5 + 0.09 * sin(elapsed * 1.15)
    let driftY = reduceMotion ? 0.42 : 0.42 + 0.05 * cos(elapsed * 0.9)

    ZStack {
      RoundedRectangle(cornerRadius: 28, style: .continuous)
        .fill(.ultraThinMaterial)
      LinearGradient(
        colors: [Self.deepForest.opacity(0.92), Self.obsidian.opacity(0.96)],
        startPoint: .top, endPoint: .bottom)
      RadialGradient(
        colors: [
          Self.emerald.opacity(steppingThrough ? 0.58 : (ignited ? 0.36 : 0.08)),
          Self.emerald.opacity(0.10),
          .clear,
        ],
        center: UnitPoint(x: driftX, y: driftY),
        startRadius: 12,
        endRadius: steppingThrough ? 520 : 340)
      // Luminous floor light spilling forward from the Gateway threshold.
      Ellipse()
        .fill(
          RadialGradient(
            colors: [
              Self.mint.opacity(portalProgress > 0.2 ? 0.28 : 0.0),
              Self.emerald.opacity(0.08),
              .clear,
            ],
            center: .center, startRadius: 6, endRadius: 220)
        )
        .frame(width: 440, height: 110)
        .offset(y: 162)
        .blur(radius: 18)
    }
  }

  @ViewBuilder
  private func gatewayPortalLayers(elapsed: Double) -> some View {
    let portalScale: CGFloat = steppingThrough ? 5.4 : 1.0
    let portalOpacity: Double = steppingThrough ? 0.0 : 1.0
    let shimmerPhase = reduceMotion ? 0.0 : sin(elapsed * 2.4) * 0.12

    ZStack {
      // Three receding illuminated arches form a 3D Gateway tunnel around the logo.
      ForEach(0..<3, id: \.self) { depth in
        let depthFactor = CGFloat(depth)
        let width: CGFloat = 216 - depthFactor * 38
        let height: CGFloat = 278 - depthFactor * 44
        let layerOpacity = max(0.18, 0.85 - Double(depth) * 0.26) + shimmerPhase

        GatewayArchShape()
          .trim(from: 0, to: portalProgress)
          .stroke(
            LinearGradient(
              colors: [
                Self.emerald.opacity(0.15),
                Self.mint.opacity(layerOpacity),
                Color.white.opacity(depth == 0 ? 0.92 : 0.45),
                Self.mint.opacity(layerOpacity),
                Self.emerald.opacity(0.15),
              ],
              startPoint: .bottomLeading, endPoint: .topTrailing),
            style: StrokeStyle(
              lineWidth: depth == 0 ? 2.6 : 1.4,
              lineCap: .round,
              lineJoin: .round)
          )
          .frame(width: width, height: height)
          .shadow(
            color: Self.emerald.opacity(depth == 0 ? 0.65 : 0.35),
            radius: depth == 0 ? 18 : 10
          )
          .scaleEffect(steppingThrough ? 1.0 + depthFactor * 0.24 : 1.0)
          .offset(y: -14 + depthFactor * 8)
      }

      // Warm inner doorway radiance that blooms right before flying through.
      GatewayArchShape()
        .fill(
          LinearGradient(
            colors: [
              Self.mint.opacity(steppingThrough ? 0.55 : (portalProgress > 0.4 ? 0.16 : 0.0)),
              Self.emerald.opacity(steppingThrough ? 0.28 : 0.04),
              .clear,
            ],
            startPoint: .top, endPoint: .bottom)
        )
        .frame(width: 206, height: 268)
        .offset(y: -14)
        .blur(radius: steppingThrough ? 24 : 12)
    }
    .scaleEffect(portalScale)
    .opacity(portalOpacity)
  }

  @ViewBuilder
  private func centerLogoAndRings(elapsed: Double) -> some View {
    let rotation = reduceMotion ? 0.0 : elapsed * 36.0
    let logoScale: CGFloat = steppingThrough ? 2.4 : (ignited ? 1.0 : 0.72)
    let logoOpacity: Double = steppingThrough ? 0.0 : (ignited ? 1.0 : 0.0)

    ZStack {
      // Precision rotating aperture ring around the Shaar emblem.
      Circle()
        .strokeBorder(
          AngularGradient(
            colors: [
              .clear,
              Self.emerald.opacity(0.2),
              Self.mint.opacity(0.82),
              Color.white.opacity(0.7),
              .clear,
            ],
            center: .center),
          lineWidth: 1.5
        )
        .frame(width: ignited ? 142 : 96, height: ignited ? 142 : 96)
        .rotationEffect(.degrees(rotation))
        .opacity(steppingThrough ? 0.0 : (ignited ? 0.85 : 0.0))

      // Subtle vertical ignition beam at the threshold.
      Capsule()
        .fill(
          LinearGradient(
            colors: [.clear, Self.mint.opacity(0.75), .clear],
            startPoint: .top, endPoint: .bottom)
        )
        .frame(width: 2, height: ignited ? 180 : 24)
        .blur(radius: 2)
        .opacity(portalProgress > 0.35 ? 0.0 : (ignited ? 0.65 : 0.0))

      Image(nsImage: Self.icon)
        .resizable()
        .interpolation(.high)
        .frame(width: 96, height: 96)
        .shadow(color: Color.black.opacity(0.55), radius: 22, x: 0, y: 12)
        .shadow(color: Self.emerald.opacity(0.48), radius: 28, x: 0, y: 0)
    }
    .offset(y: -26)
    .scaleEffect(logoScale)
    .opacity(logoOpacity)
  }

  private var wordmarkOverlay: some View {
    VStack(spacing: 6) {
      Spacer()
      Text(verbatim: "שער")
        .font(.system(size: 34, weight: .semibold, design: .rounded))
        .tracking(wordmarkVisible ? 1.5 : 6.0)
        .foregroundStyle(
          LinearGradient(
            colors: [.white, Self.mint.opacity(0.88)],
            startPoint: .top, endPoint: .bottom))
      Text(SettingsL10n.string("A gateway to your web."))
        .font(.system(size: 14.5, weight: .regular))
        .tracking(0.3)
        .foregroundStyle(.white.opacity(0.76))
    }
    .padding(.bottom, 54)
    .opacity(steppingThrough ? 0.0 : (wordmarkVisible ? 1.0 : 0.0))
    .offset(y: wordmarkVisible ? 0 : 10)
  }

  private func runChoreography() {
    startedAt = Date()
    if reduceMotion {
      ignited = true
      portalProgress = 1.0
      wordmarkVisible = true
      return
    }
    // Beat 1: Crisp threshold ignition + logo spring bloom.
    withAnimation(.spring(response: 0.62, dampingFraction: 0.80)) {
      ignited = true
    }
    // Beat 2: Architectural Gateway arches draw around the logo.
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(320))
      withAnimation(.easeInOut(duration: 1.15)) {
        portalProgress = 1.0
      }
      try? await Task.sleep(for: .milliseconds(340))
      withAnimation(.spring(response: 0.68, dampingFraction: 0.86)) {
        wordmarkVisible = true
      }
      // Beat 3: Hold briefly at the open luminous Gateway, then fly through it.
      try? await Task.sleep(for: .milliseconds(1650))
      withAnimation(.timingCurve(0.42, 0.0, 0.82, 0.18, duration: 0.78)) {
        steppingThrough = true
      }
    }
  }
}
