// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import SwiftUI

/// Plays a rotating curated launch sound and presents an Apple-style translucent
/// gateway reveal while Shaar finishes opening its windows.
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

  /// Presents the floating glass gateway splash and plays the next curated launch sound.
  /// Runs asynchronously without blocking Chromium or window restoration.
  func present() {
    guard splashWindow == nil else { return }
    playNextLaunchSound()
    showSplash()
  }

  func dismissImmediately() {
    dismissTask?.cancel()
    dismissTask = nil
    splashWindow?.orderOut(nil)
    splashWindow = nil
  }

  private func playNextLaunchSound() {
    guard Self.isSoundEnabled else { return }
    let index = UserDefaults.standard.integer(forKey: Self.soundIndexKey)
    let chosen = Self.soundNames[abs(index) % Self.soundNames.count]
    UserDefaults.standard.set((index + 1) % Self.soundNames.count, forKey: Self.soundIndexKey)

    guard let url = Self.audioURL(named: chosen) else { return }
    do {
      let player = try AVAudioPlayer(contentsOf: url)
      player.volume = 0.55
      player.prepareToPlay()
      player.play()
      audioPlayer = player
    } catch {
      audioPlayer = nil
    }
  }

  private static func audioURL(named name: String) -> URL? {
    if let bundled = Bundle.main.url(forResource: name, withExtension: "m4a", subdirectory: "Audio")
    {
      return bundled
    }
    let devURL = URL(filePath: "Resources/Audio/\(name).m4a")
    return FileManager.default.fileExists(atPath: devURL.path) ? devURL : nil
  }

  private func showSplash() {
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let size = NSSize(width: 320, height: 256)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.level = .floating
    window.ignoresMouseEvents = true
    window.collectionBehavior = [.canJoinAllSpaces, .transient]
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = NSHostingView(
      rootView: LaunchSplashView(reduceMotion: reduceMotion))
    window.center()
    window.orderFront(nil)
    splashWindow = window

    NSAnimationContext.runAnimationGroup { context in
      context.duration = reduceMotion ? 0.15 : 0.34
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      window.animator().alphaValue = 1
    }

    dismissTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(reduceMotion ? 900 : 1750))
      guard let self, let current = self.splashWindow else { return }
      NSAnimationContext.runAnimationGroup(
        { context in
          context.duration = reduceMotion ? 0.18 : 0.45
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
}

private struct LaunchSplashView: View {
  let reduceMotion: Bool
  @State private var revealed = false

  private static let emerald = Color(red: 0.16, green: 0.76, blue: 0.48)

  private static var icon: NSImage {
    let bundled = Bundle.main.url(forResource: "Shaar", withExtension: "icns")
    let preview = URL(filePath: "Resources/Branding/Shaar.icns")
    return NSImage(contentsOf: bundled ?? preview) ?? NSImage()
  }

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 28, style: .continuous)
        .fill(.ultraThinMaterial)
      RoundedRectangle(cornerRadius: 28, style: .continuous)
        .fill(
          LinearGradient(
            colors: [
              Color(red: 0.03, green: 0.22, blue: 0.16).opacity(0.62),
              Color(red: 0.02, green: 0.08, blue: 0.06).opacity(0.78),
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing))
      RadialGradient(
        colors: [
          Self.emerald.opacity(revealed ? 0.34 : 0.12),
          Self.emerald.opacity(0.05),
          .clear,
        ],
        center: UnitPoint(x: 0.5, y: 0.40),
        startRadius: 8,
        endRadius: revealed ? 160 : 90)
      Circle()
        .strokeBorder(
          LinearGradient(
            colors: [Self.emerald.opacity(0.55), Color.white.opacity(0.18), .clear],
            startPoint: .top, endPoint: .bottom),
          lineWidth: 1.5
        )
        .frame(width: revealed ? 128 : 84, height: revealed ? 128 : 84)
        .opacity(revealed ? 0.0 : 0.75)
        .offset(y: -24)

      VStack(spacing: 14) {
        Image(nsImage: Self.icon)
          .resizable()
          .interpolation(.high)
          .frame(width: 84, height: 84)
          .scaleEffect(revealed || reduceMotion ? 1.0 : 0.86)
          .shadow(color: Color.black.opacity(0.45), radius: 18, x: 0, y: 10)
          .shadow(color: Self.emerald.opacity(0.32), radius: 24, x: 0, y: 2)
        VStack(spacing: 3) {
          Text(verbatim: "שער")
            .font(.system(size: 28, weight: .semibold, design: .rounded))
            .foregroundStyle(
              LinearGradient(
                colors: [.white, Color.white.opacity(0.84)],
                startPoint: .top, endPoint: .bottom))
          Text(SettingsL10n.string("A gateway to your web."))
            .font(.system(size: 12.5, weight: .regular))
            .foregroundStyle(.white.opacity(0.72))
        }
        .opacity(revealed || reduceMotion ? 1.0 : 0.0)
        .offset(y: revealed || reduceMotion ? 0 : 6)
      }
      .padding(24)
    }
    .frame(width: 320, height: 256)
    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 28, style: .continuous)
        .strokeBorder(
          LinearGradient(
            colors: [Color.white.opacity(0.28), Color.white.opacity(0.06)],
            startPoint: .topLeading, endPoint: .bottomTrailing),
          lineWidth: 1)
    )
    .onAppear {
      guard !reduceMotion else {
        revealed = true
        return
      }
      withAnimation(.spring(response: 0.72, dampingFraction: 0.82)) {
        revealed = true
      }
    }
  }
}
