// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

enum MediaPlaybackState: String, Sendable {
  case none, paused, playing
}

/// Media Session actions a page can support. Raw values are the Media Session action names.
enum MediaSessionAction: String, CaseIterable, Sendable {
  case play, pause
  case previousTrack = "previoustrack"
  case nextTrack = "nexttrack"
  case seekBackward = "seekbackward"
  case seekForward = "seekforward"
  case seekTo = "seekto"
}

enum PictureInPictureAction: String, Sendable {
  case previous = "previoustrack"
  case next = "nexttrack"
  case microphone = "togglemicrophone"
  case camera = "togglecamera"
  case hangUp = "hangup"
}

struct PictureInPictureClock: Equatable, Sendable {
  private let start: Double
  private let received: Double
  let duration: Double
  let rate: Double

  init?(_ sample: [String: Any], now: Double = ProcessInfo.processInfo.systemUptime) {
    func number(_ key: String) -> Double? {
      guard let value = sample[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
        value.doubleValue.isFinite, value.doubleValue >= 0
      else { return nil }
      return value.doubleValue
    }
    guard let duration = number("duration"), duration > 0, duration <= 86400,
      let position = number("position"), position <= duration,
      let rate = number("rate"), rate <= 16, let age = number("ageMs")
    else { return nil }
    self.duration = duration
    self.rate = rate
    start = min(duration, position + age / 1000 * rate)
    received = now
  }

  func position(at now: Double = ProcessInfo.processInfo.systemUptime) -> Double {
    min(duration, start + max(0, now - received) * rate)
  }
}

/// The video in Chromium's picture-in-picture window.
struct PictureInPictureVideo: Equatable, Sendable {
  var isPlaying: Bool
  /// A live stream has no duration to skip within.
  var isLive: Bool
  var actions: Set<PictureInPictureAction> = []
  var clock: PictureInPictureClock?
  var microphoneOn: Bool?
  var cameraOn: Bool?

  init(isPlaying: Bool, isLive: Bool) {
    self.isPlaying = isPlaying
    self.isLive = isLive
  }

  init?(payload: Any?) {
    guard let payload = payload as? [String: Any] else { return nil }
    self.init(
      isPlaying: payload["playing"] as? Bool ?? false, isLive: payload["live"] as? Bool ?? true)
    let names = payload["actions"] as? [String] ?? []
    actions = Set(names.compactMap(PictureInPictureAction.init(rawValue:)))
    if !isLive, let sample = payload["position"] as? [String: Any] {
      clock = PictureInPictureClock(sample)
    }
    microphoneOn = ["on": true, "muted": false][payload["microphone"] as? String ?? ""]
    cameraOn = ["on": true, "off": false][payload["camera"] as? String ?? ""]
  }
}

/// One tab's playback as reported by the engine bridge.
struct MediaSessionState: Equatable, Sendable {
  var playbackState: MediaPlaybackState
  var title: String
  var artist: String
  var album: String
  var artwork: URL?
  var actions: Set<MediaSessionAction>
  var hasVideo: Bool
  /// Finite video with no audio track. Older engines omit this evidence.
  var videoOnlyClip = false
  var canSeek: Bool
  var muted: Bool
  /// Whether Shaar can mute the tab and set its volume.
  var canMute = true
  /// The playing element is muted or at zero volume in the page.
  var silent: Bool
  /// Nil when the reporting frame has no media element whose volume can be changed.
  var volume: Double?
  var pictureInPicture: PictureInPictureVideo?

  init(
    playbackState: MediaPlaybackState, title: String = "", artist: String = "",
    album: String = "", artwork: URL? = nil, actions: Set<MediaSessionAction> = [],
    hasVideo: Bool = false, canSeek: Bool = false, muted: Bool = false, silent: Bool = false,
    pictureInPicture: PictureInPictureVideo? = nil, volume: Double? = nil
  ) {
    self.playbackState = playbackState
    self.title = title
    self.artist = artist
    self.album = album
    self.artwork = artwork
    self.actions = actions
    self.hasVideo = hasVideo
    self.canSeek = canSeek
    self.muted = muted
    self.silent = silent
    self.pictureInPicture = pictureInPicture
    self.volume = volume.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
  }

  /// Parses the bridge payload. Unknown action names are ignored; a missing or unknown
  /// playback state rejects the payload.
  init?(payload: [String: Any]) {
    guard let raw = payload["playbackState"] as? String,
      let playbackState = MediaPlaybackState(rawValue: raw)
    else { return nil }
    let names = payload["actions"] as? [String] ?? []
    self.init(
      playbackState: playbackState,
      title: payload["title"] as? String ?? "",
      artist: payload["artist"] as? String ?? "",
      album: payload["album"] as? String ?? "",
      artwork: Self.artworkURL(payload["artwork"]),
      actions: Set(names.compactMap(MediaSessionAction.init(rawValue:))),
      hasVideo: payload["hasVideo"] as? Bool ?? false,
      canSeek: payload["canSeek"] as? Bool ?? false,
      muted: payload["muted"] as? Bool ?? false,
      silent: payload["silent"] as? Bool ?? false,
      pictureInPicture: PictureInPictureVideo(payload: payload["pictureInPicture"]),
      volume: Self.parseVolume(payload["volume"]))
    videoOnlyClip = hasVideo && payload["videoOnlyClip"] as? Bool == true
  }

  var isPlaying: Bool { playbackState == .playing }

  /// A native session can play without exposing an element volume.
  var isPlayingUnmuted: Bool { isPlaying && !silent && !muted && volume != 0 }

  var prefersPlaybackControls: Bool { isPlayingUnmuted && !videoOnlyClip }

  func supports(_ action: MediaSessionAction) -> Bool { actions.contains(action) }

  /// Pause while playing, play otherwise; nil when the page cannot do that.
  var playPauseAction: MediaSessionAction? {
    let action: MediaSessionAction = isPlaying ? .pause : .play
    return supports(action) ? action : nil
  }

  private static func artworkURL(_ value: Any?) -> URL? {
    guard let text = value as? String, let url = URL(string: text),
      ["http", "https"].contains(url.scheme?.lowercased()),
      let host = url.host(), !host.isEmpty, url.user == nil, url.password == nil,
      url.port.map({ (0...65535).contains($0) }) ?? true
    else { return nil }
    return url
  }

  private static func parseVolume(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID()
    else { return nil }
    return number.doubleValue
  }
}

/// A user command for one tab's media.
enum MediaCommand: Equatable, Sendable {
  /// `seconds` is the offset for seeking backward or forward (zero uses the page's default)
  /// and the position for seeking to.
  case perform(MediaSessionAction, seconds: TimeInterval = 0)
  case setMuted(Bool)
  case setVolume(Double)
}
