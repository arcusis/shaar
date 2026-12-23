# Automatic picture-in-picture

Introduced in [PR #329](https://github.com/arcusis/shaar/pull/329) and extended in #3766, #3784 and #3787.

## Triggers

When a page with a playing, audible video leaves the screen, Shaar asks the page, with a user gesture, to open Chromium's own video picture-in-picture window for its largest playing video. The request runs before the native selection changes. A page counts as off screen when:

- another tab, Shaar Space or split selection replaces it;
- the window is minimized, or on a single display it is not key and another normal window (or another app's modal panel) sits in front of it, or it is already covered or on another Space. These count at once;
- the window is fully covered or on another macOS Space while still key, and still is 150 ms later.

`WindowPresence` holds these rules and is the only place that decides whether a window has left. `BrowserEngine.handOffPictureInPicture()` gives it the window's current state (`WindowReport`) after every key, minimize, occlusion, Space and active-application notification (shared by main browser windows and Mini windows through `WindowPresenceObservers`), at the end of a fullscreen transition, and on every media report and selection change. `AutoPictureInPicture` then decides what to do with the pages. With more than one display, losing key status alone does not count, because Shaar can still be visible on another screen (#3766). On a single display, when the window is visible, on the active Space and not behind another normal window or another app's modal panel (excluding the window's own sheets and child windows, floating picture-in-picture windows and desktop elements), it counts as on screen regardless of which app is active (#4039).

### Native fullscreen is not a departure (#3955)

Opening picture-in-picture for a video that fills the fullscreen element ends the fullscreen, because Chromium's `PictureInPictureControllerImpl` exits it. So a window that macOS is moving into fullscreen must not count as gone.

Measured in the shipping app on a macOS 26 runner, entering fullscreen:

| Time | What AppKit says about the window |
|---:|---|
| 0 ms | `toggleFullScreen:` |
| 351 ms | covered, and on another Space |
| 776 ms | on the active Space, still covered |
| 894 ms | `NSWindowDidEnterFullScreenNotification` |
| 902 ms | occlusion change, **still covered** |
| 916 ms | occlusion change, visible |

Leaving fullscreen gives the same order. The gap after the end of the transition has no fixed length, so no delay is long enough to be safe. The rules are:

- While the transition runs (`BrowserStore.isFullscreenTransitioning`), nothing changes: a window that was on screen stays on screen, and one that had left stays away.
- After it, a window that was on screen stays on screen until macOS has shown it once, however long that takes. The wait ends early only if the window loses the keyboard, which means that the user left during the animation.
- The second half of the first rule matters when the user leaves a fullscreen video. Picture-in-picture opens, Chromium ends the fullscreen, and the native exit that follows must not count as a return and close the window (#3961).

The first fix (#3959) ignored the window only until `NSWindowDidEnterFullScreenNotification`, and its tests let the simulated window become visible before that. It moved the failure from the animation to the 22 ms after it.

Not covered: a user who moves to another Space with the trackpad in the moment between the end of the animation and the first drawing of the window, while Shaar keeps the keyboard. Picture-in-picture then opens at the next departure.

When the app in another fullscreen Space quits, macOS can activate Finder or Shaar about 240 ms before it reveals the browser window's Space, and can give the keyboard to Finder (with no Finder window on this Space) or to the floating picture-in-picture window instead of the browser window (#4039). Because the browser window is visible on the active Space with no normal window or other app's modal panel in front of it, `WindowReport` counts it as on screen and closes automatic picture-in-picture without taking the keyboard from another app. `spaceOrActivationChanged()` also schedules one bounded 350 ms recheck when an open picture-in-picture window still sees the browser window off screen after an activation or Space notification, in case macOS reveals the Space after the notification. Similarly, when a single-display window resigns key or another app activates while a visible eligible page is still on screen, a bounded short-step check (every 50 ms up to 600 ms, stopping immediately as soon as a front window appears, the page becomes hidden, or the browser regains key, departs or closes) catches a newly launched app's window that commits to WindowServer after activation.

A page with camera, microphone or screen capture active, such as a Google Meet or Microsoft Teams call, qualifies even without a playing, audible video. Pages that register `enterpictureinpicture` take the same path: since the change to the Shaar engine, `engineHandlesAutoPictureInPictureForTabID:` always answers no, and in a real window the page's handler was never called (#3955). The rules above therefore cover these pages too.

Returning to the page closes a window that Shaar opened automatically. A window the user opened stays open. Back to Tab selects the owning tab and Space. Private tabs keep their own activation path.

## Setting

The setting is per site (lowercased http or https host) and per profile, on by default, and stored in preferences. `BrowserStore.automaticPictureInPictureAllowed(for:profileID:)` and `setAutomaticPictureInPicture(_:for:profileID:)` are the shared API for site controls. When a site is off, Shaar does not open the window and the page script withholds the page's `enterpictureinpicture` handler from Chromium, which turns off Chromium's automatic picture-in-picture for that page as well.

## Eligibility and scope

Muted, zero-volume, paused and audio-only media do not qualify. The automatic request goes to the document that owns the playing video, so it covers players in cross-origin iframes as well as main-frame videos. `scripts/test-fullscreen.py` checks both; see [[HTML5_Fullscreen_Video]].

## Request ownership

Each automatic request belongs to one document of one tab (#3784):

- Quick tab switches can race the reply to an earlier request. One accepted request owns the window; a later request that the page rejects settles only its own attempt and does not clear the earlier ownership.
- Manually opened windows are independent of automatic ownership.
- Ownership ends when the window closes, the document navigates or the tab is removed. A manual window that opens while an automatic request is still waiting for its window event cannot inherit that request, because the wait is bounded (11 seconds).
- The hold on tab activation while a window opens is bounded as well (400 ms fallback), so a slow or failed request cannot block the tab switch.

## Engine behavior

Engine 59 (#3787) separates picture-in-picture polling from the deadline for a stalled browser thread, and Chromium reports the native window state as soon as it changes, even when the element sample is stale. Shaar keeps a confirmed automatic request alive long enough to see a paused player report its window, and still invalidates it on closure and navigation. On engine 58, browser delays of 2.2 and 2.3 seconds left an automatic window open after the user returned to the tab; engine 59 closes it.

## Document Picture-in-Picture (#3947)

`documentPictureInPicture.requestWindow()` opens Chromium's standalone floating window, with its origin bar, Back to Tab and Close. Tab adoption used to take the document's WebContents first and show it as a blank tab.

- The engine turns on Chromium's `DocumentPipStandaloneWindow` feature (`shaar_lifecycle.cc`). Chromium's default window for these documents is a `Browser` window, which Shaar never shows. The feature is off by default upstream, so check it on every Chromium update. Chromium reads a single `--enable-features` switch, so in testing mode the features in `SHAAR_ENGINE_TEST_SWITCHES` join this one (patch 0079) instead of being rejected as an attempt to replace it.
- Back to Tab, and `window.focus()` from the page, send a tab `activationRequested` event. The bridge delivers it to `onTabActivationRequest`, the same path the video window uses. For a private tab the bridge calls `onPrivateTabActivationRequest`, which selects the tab in its private window. The window comes forward for Back to Tab only (see [[Native_Window_Ownership]]).
- Chromium keeps one picture-in-picture window at a time. While a document window is open, the engine refuses `SHAAR_OP_MEDIA_ENTER_PIP` with `SHAAR_CONFLICT`, so an automatic video request cannot close it.
- A tab with a document window stays awake.

## Verification

`AutoPictureInPictureTests` and `SiteSettingKeyTests` cover state and host-key normalization, and `WindowPresenceTests` covers when a window has left. `MediaSessionProbe` checks tab and Space departure and return, per-site opt-out, rapid tab switches and engine picture-in-picture events against silent loopback media, and compares the fixture video, Chromium's report and the native controls. These checks use controlled pages. Physical multi-display transitions, a visible system picture-in-picture panel and signed-in streaming or meeting services are not covered. The visible per-site toggle lives in [[Site_Control_Center]].

Related: [[Media_Playback]], [[Picture_In_Picture_Controls]], [[Profile_Space_Isolation]], [[Media_Consent]], [[Shaar_0.3_Releases]].
