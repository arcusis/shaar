// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import BrowserCore
import SwiftUI
import Testing

@testable import ArcusisBrowser

@Suite @MainActor
struct SidebarMediaPlayerTests {
  @Test func muteKeyboardFocusRevealsVolumeControl() {
    #expect(SidebarMediaPlayer.showsVolumeControl(pointerRevealed: false, keyboardFocused: true))
    #expect(SidebarMediaPlayer.showsVolumeControl(pointerRevealed: true, keyboardFocused: false))
    #expect(!SidebarMediaPlayer.showsVolumeControl(pointerRevealed: false, keyboardFocused: false))
  }

  @Test func voiceOverFocusOnMuteOrVolumeKeepsVolumeControlAvailable() {
    #expect(
      SidebarMediaPlayer.showsVolumeControl(
        pointerRevealed: false, keyboardFocused: false, accessibilityFocused: true))
    #expect(
      !SidebarMediaPlayer.showsVolumeControl(
        pointerRevealed: false, keyboardFocused: false, accessibilityFocused: false))
  }

  @Test func skipIgnoresUnsupportedAndNonSeekActions() {
    var commands: [MediaCommand] = []
    let player = SidebarMediaPlayer(
      item: MiniPlayerItem(
        tabID: UUID(), pageTitle: "Clip", favicon: nil,
        state: MediaSessionState(playbackState: .playing, actions: [.play, .pause])),
      onSelect: {}, onCommand: { commands.append($0) })

    player.skip(.seekBackward)
    player.skip(.seekForward)
    player.skip(.play)

    #expect(commands.isEmpty)
  }

  @Test func allSixControlsFitWithinSidebarWidthWithoutSkewingSidebar() throws {
    var session = BrowserSession.fresh()
    let openedMusic = session.open(URL(string: "https://music.example")!)
    let music = try #require(openedMusic)
    let openedReading = session.open(URL(string: "https://reading.example")!)
    _ = try #require(openedReading)
    let store = BrowserStore(sessionFile: nil, session: session)
    store.media.update(
      music,
      state: MediaSessionState(
        playbackState: .playing,
        title: "Lost in the View (Extended Director's Cut)",
        artist: "Elderbrook & Friends",
        actions: [.play, .pause, .previousTrack, .nextTrack, .seekBackward, .seekForward],
        canSeek: true,
        volume: 0.6))
    let item = try #require(store.miniPlayerItem)

    let contentWidth = BrowserChromeLayout.sidebarWidth - 28
    let playerHost = NSHostingView(
      rootView: SidebarMediaPlayer(item: item, onSelect: {}, onCommand: { _ in })
        .frame(width: contentWidth))
    playerHost.frame = NSRect(x: 0, y: 0, width: contentWidth, height: 120)
    playerHost.layoutSubtreeIfNeeded()
    #expect(playerHost.fittingSize.width <= contentWidth)

    var measuredFooterFrame: CGRect?
    let sidebar = BrowserSidebar(store: store)
      .onPreferenceChange(SidebarFooterBoundsPreferenceKey.self) { measuredFooterFrame = $0 }
      .frame(width: BrowserChromeLayout.sidebarWidth, height: 520)
    let sidebarHost = NSHostingView(rootView: sidebar)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: BrowserChromeLayout.sidebarWidth, height: 520),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = sidebarHost
    defer {
      window.contentView = nil
      window.close()
    }
    sidebarHost.layoutSubtreeIfNeeded()

    #expect(sidebarHost.fittingSize.width <= BrowserChromeLayout.sidebarWidth)
    let footer = try #require(measuredFooterFrame)
    #expect(abs(footer.minX - 14) <= 1)
    #expect(abs(footer.maxX - (BrowserChromeLayout.sidebarWidth - 14)) <= 1)
  }
}
