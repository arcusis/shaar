// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Testing

@testable import ArcusisBrowser
@testable import ShaarVerification

@Suite @MainActor struct MediaSessionEvidenceTests {
  @Test func fixtureNeedsParsedDOMRegisteredHandlersAndLiveCanvasBeforeGesture() {
    let ready: [String: Any] = ["domReady": true, "handlersReady": true, "liveCanvas": true]
    #expect(!MediaSessionProbe.FixturePlayback(nil).readyForGesture)
    #expect(MediaSessionProbe.FixturePlayback(ready).readyForGesture)
    for field in ready.keys {
      var incomplete = ready
      incomplete[field] = false
      #expect(!MediaSessionProbe.FixturePlayback(incomplete).readyForGesture)
      incomplete[field] = nil
      #expect(!MediaSessionProbe.FixturePlayback(incomplete).readyForGesture)
    }
  }

  @Test func playbackNeedsDecodedVideoStillPlayingFromTheLiveSource() {
    var sample: [String: Any] = [
      "domReady": true, "handlersReady": true, "liveCanvas": true, "title": "Private title",
    ]
    #expect(!MediaSessionProbe.FixturePlayback(sample).started)
    sample["playing"] = true
    #expect(!MediaSessionProbe.FixturePlayback(sample).started)
    sample["decoded"] = true
    #expect(MediaSessionProbe.FixturePlayback(sample).started)
    sample["playing"] = false
    #expect(!MediaSessionProbe.FixturePlayback(sample).started)
    sample["playing"] = true
    sample["liveCanvas"] = false
    let stopped = MediaSessionProbe.FixturePlayback(sample)
    #expect(!stopped.started)
    #expect(stopped.detail.contains("liveCanvas=false"))
    #expect(!stopped.detail.contains("Private title"))
  }

  @Test func decodedFrameAndAuthoredMetadataMayArriveInEitherOrder() {
    var state = MediaSessionState(playbackState: .playing, hasVideo: true)
    #expect(!MediaSessionProbe.isAuthoredPlaybackReady(state))
    state.artist = "Artist"
    #expect(!MediaSessionProbe.isAuthoredPlaybackReady(state))
    state.album = "Album"
    #expect(MediaSessionProbe.isAuthoredPlaybackReady(state))
    state.hasVideo = false
    #expect(!MediaSessionProbe.isAuthoredPlaybackReady(state))
    state.hasVideo = true
    state.artist = ""
    #expect(!MediaSessionProbe.isAuthoredPlaybackReady(state))
  }

  @Test func timeoutDistinguishesMissingSessionFromStaleMetadataWithoutPrintingTitles() {
    let missing = MediaSessionProbe.timeoutMessage(line: 71, state: nil, element: nil)
    #expect(missing == "Timed out waiting for a media session at line 71.")
    let state = MediaSessionState(
      playbackState: .paused, title: "Fixture song", artist: "Fixture artist", actions: [.play],
      hasVideo: true, muted: true, silent: true,
      pictureInPicture: PictureInPictureVideo(isPlaying: false, isLive: true), volume: 0)
    let message = MediaSessionProbe.timeoutMessage(line: 42, state: state, element: ["volume": 0.5])
    #expect(message.contains("line 42: paused"))
    #expect(message.contains("0.5"))
    #expect(message.contains("video=true, artist=true, album=false, artwork=false, actions=1"))
    #expect(message.contains("muted=true, silent=true, pip=true"))
    #expect(!message.contains("Fixture"))
  }

  @Test func pictureInPictureRequiresTheExpectedFixtureElementAndHostReport() {
    let video: [String: Any] = ["open": true, "active": "video"]
    let clip: [String: Any] = ["open": true, "active": "clip"]
    func opened(
      _ page: [String: Any]?, _ element: MediaSessionProbe.FixtureVideo,
      reported: Bool = true, controls: MediaSessionProbe.FixtureControls = .attached
    ) -> Bool {
      MediaSessionProbe.pictureInPictureMatches(
        page, element: element, open: true, reported: reported, controls: controls)
    }

    #expect(opened(video, .video))
    #expect(opened(clip, .clip))
    #expect(!opened(video, .clip))
    #expect(!opened(clip, .video))
    #expect(!opened(video, .video, reported: false))
    #expect(!opened(video, .video, controls: .pending))
    #expect(!opened(video, .video, controls: .detached))
    #expect(!opened(nil, .video))
    #expect(!opened(["open": true, "active": "other"], .video))
  }

  @Test func pictureInPictureFailureReportsOnlyKnownFixtureStates() {
    let detail = MediaSessionProbe.pictureInPictureDetail([
      "active": "private element", "title": "private title", "visibility": "hidden",
      "ready": 4, "pipError": true,
    ])
    #expect(detail.contains("active=other"))
    #expect(detail.contains("hidden=true"))
    #expect(detail.contains("pipError=true"))
    #expect(!detail.contains("private"))
    #expect(MediaSessionProbe.pictureInPictureDetail(nil) == "page unavailable")
  }

  @Test func pictureInPictureCloseRequiresValidPageAndDetachedControls() {
    let closed: [String: Any] = ["open": false, "active": "none"]
    func didClose(
      _ page: [String: Any]?, reported: Bool = false,
      controls: MediaSessionProbe.FixtureControls = .detached
    ) -> Bool {
      MediaSessionProbe.pictureInPictureMatches(
        page, element: .video, open: false, reported: reported, controls: controls)
    }

    #expect(didClose(closed))
    #expect(!didClose(nil))
    #expect(!didClose(["active": "none"]))
    #expect(!didClose(["open": false]))
    #expect(!didClose(["open": true, "active": "none"]))
    #expect(!didClose(["open": false, "active": "clip"]))
    #expect(!didClose(closed, reported: true))
    #expect(!didClose(closed, controls: .pending))
    #expect(!didClose(closed, controls: .attached))
  }
}
