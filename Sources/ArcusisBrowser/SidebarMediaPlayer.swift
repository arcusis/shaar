// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import SwiftUI

/// Compact controls for media playing in a tab that is not on screen. Track and play/pause
/// buttons appear only for actions the page supports; mute uses the engine's tab mute and is
/// absent where the engine has none.
struct SidebarMediaPlayer: View {
  private enum FocusedControl: Hashable {
    case mute
    case volume
  }

  @Environment(\.colorScheme) private var colorScheme
  @State var volumeIsVisible = false
  @State private var pointerIsInside = false
  @State private var editingVolume = false
  @State private var draftVolume: Double?
  @FocusState private var focusedControl: FocusedControl?
  @AccessibilityFocusState private var accessibilityFocusedControl: FocusedControl?
  let item: MiniPlayerItem
  let onSelect: () -> Void
  let onCommand: (MediaCommand) -> Void

  private var state: MediaSessionState { item.state }

  var canSkipBackward: Bool { state.supports(.seekBackward) }
  var canSkipForward: Bool { state.supports(.seekForward) }

  func skip(_ action: MediaSessionAction) {
    guard action == .seekBackward || action == .seekForward,
      state.supports(action)
    else { return }
    onCommand(.perform(action, seconds: 10))
  }

  private var title: String {
    state.title.isEmpty ? item.pageTitle : state.title
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      pageButton
      HStack(spacing: 0) {
        if state.supports(.previousTrack) {
          control("backward.end.fill", label: PanelsL10n.string("Previous track"), id: "previous") {
            onCommand(.perform(.previousTrack))
          }
        }
        if canSkipBackward {
          control(
            "gobackward.10", label: PanelsL10n.string("Skip Back 10 Seconds"), id: "skip-back"
          ) {
            skip(.seekBackward)
          }
        }
        if let playPause = state.playPauseAction {
          control(
            playPause == .pause ? "pause.fill" : "play.fill",
            label: PanelsL10n.string(playPause == .pause ? "Pause" : "Play"), id: "play-pause"
          ) {
            onCommand(.perform(playPause))
          }
        }
        if canSkipForward {
          control(
            "goforward.10", label: PanelsL10n.string("Skip Forward 10 Seconds"), id: "skip-forward"
          ) {
            skip(.seekForward)
          }
        }
        if state.supports(.nextTrack) {
          control("forward.end.fill", label: PanelsL10n.string("Next track"), id: "next") {
            onCommand(.perform(.nextTrack))
          }
        }
        Spacer(minLength: 0)
        if state.canMute { muteControl }
      }
      .environment(\.layoutDirection, .leftToRight)
      if state.canMute,
        Self.showsVolumeControl(
          pointerRevealed: volumeIsVisible, keyboardFocused: focusedControl != nil,
          accessibilityFocused: accessibilityFocusedControl != nil)
      {
        volumeControl
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .background(cardFill, in: RoundedRectangle(cornerRadius: 10))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .strokeBorder(Color.primary.opacity(0.06))
        .allowsHitTesting(false)
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel(PanelsL10n.format("Now playing: %@", .string(title)))
    .accessibilityIdentifier("sidebar-media-player")
    .onHover {
      pointerIsInside = $0
      if !$0 && !editingVolume { volumeIsVisible = false }
    }
    .onChange(of: state.volume) { _, _ in
      if !editingVolume { draftVolume = nil }
    }
    .onChange(of: item.tabID) { _, _ in
      draftVolume = nil
      volumeIsVisible = false
      editingVolume = false
    }
    .onChange(of: focusedControl) { _, focused in
      if focused == .mute { volumeIsVisible = true }
    }
  }

  private var muteControl: some View {
    control(
      state.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
      label: PanelsL10n.string(state.muted ? "Unmute" : "Mute"), id: "mute"
    ) {
      volumeIsVisible = true
      onCommand(.setMuted(!state.muted))
    }
    .focused($focusedControl, equals: .mute)
    .accessibilityFocused($accessibilityFocusedControl, equals: .mute)
    .onHover { if $0 { volumeIsVisible = true } }
  }

  private var volumeControl: some View {
    Slider(
      value: Binding(
        get: { draftVolume ?? state.volume ?? 0 },
        set: {
          draftVolume = $0
          onCommand(.setVolume($0))
        }), in: 0...1,
      onEditingChanged: { editing in
        editingVolume = editing
        if !editing {
          draftVolume = nil
          if !pointerIsInside { volumeIsVisible = false }
        }
      }
    ) {
      Text(PanelsL10n.string("Volume"))
    }
    .labelsHidden()
    .controlSize(.small)
    .disabled(state.volume == nil)
    .accessibilityLabel(PanelsL10n.string("Volume"))
    .accessibilityValue(volumeAccessibilityValue)
    .accessibilityIdentifier("sidebar-media-volume")
    .accessibilityFocused($accessibilityFocusedControl, equals: .volume)
    .environment(\.layoutDirection, .leftToRight)
    .focused($focusedControl, equals: .volume)
  }

  static func showsVolumeControl(
    pointerRevealed: Bool, keyboardFocused: Bool, accessibilityFocused: Bool = false
  ) -> Bool {
    pointerRevealed || keyboardFocused || accessibilityFocused
  }

  private var volumeAccessibilityValue: String {
    guard state.volume != nil else { return PanelsL10n.string("Unavailable") }
    let percentage = Int(((draftVolume ?? state.volume ?? 0) * 100).rounded())
    return PanelsL10n.plural("%d percent", count: percentage)
  }

  /// A raised card on the tinted sidebar in both appearances.
  private var cardFill: Color {
    colorScheme == .dark ? .white.opacity(0.1) : .white.opacity(0.7)
  }

  private var pageButton: some View {
    Button(action: onSelect) {
      HStack(spacing: 8) {
        siteIcon
        VStack(alignment: .leading, spacing: 0) {
          Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
          if !state.artist.isEmpty {
            Text(state.artist).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        .truncationMode(.tail)
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(PanelsL10n.string("Show the playing tab"))
    .accessibilityLabel(PanelsL10n.format("Show %@", .string(title)))
    .accessibilityIdentifier("sidebar-media-select")
  }

  @ViewBuilder private var siteIcon: some View {
    if let favicon = item.favicon {
      Image(nsImage: favicon).resizable().scaledToFit().frame(width: 16, height: 16)
    } else {
      Image(systemName: "music.note").font(.system(size: 12)).foregroundStyle(.secondary)
        .frame(width: 16, height: 16)
    }
  }

  private func control(
    _ symbol: String, label: String, id: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12))
        .foregroundStyle(Color.primary.opacity(0.7))
        .frame(minWidth: 0, idealWidth: 26, maxWidth: 26)
        .frame(height: 24)
        .contentShape(Rectangle())
    }
    .layoutPriority(1)
    .buttonStyle(.plain)
    .help(label)
    .accessibilityLabel(label)
    .accessibilityIdentifier("sidebar-media-\(id)")
  }
}
