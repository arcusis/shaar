# Automatic picture-in-picture

## Triggers

When a page with a playing, audible video leaves the screen, Shaar asks the page, with a user gesture, to open Chromium's own video picture-in-picture window for its largest playing video. The request runs before the native selection changes. A page counts as off screen when:

- another tab, Shaar Space or split selection replaces it;
- the window is minimized, or on a single display it is not key and another normal window (or another app's modal panel) sits in front of it, or it is already covered or on another Space. These count at once;
- the window is fully covered or on another macOS Space while still key, and still is 150 ms later.

`WindowPresence` holds these rules and is the only place that decides whether a window has left. `BrowserEngine.handOffPictureInPicture()` gives it the window's current state (`WindowReport`) after every key, minimize, occlusion, Space and active-application notification (shared by main browser windows and Mini windows through `WindowPresenceObservers`), at the end of a fullscreen transition, and on every media report and selection change. `AutoPictureInPicture` then decides what to do with the pages. With more than one display, losing key status alone does not count, because Shaar can still be visible on another screen. On a single display, when the window is visible, on the active Space and not behind another normal window or another app's modal panel (excluding the window's own sheets and child windows, floating picture-in-picture windows and desktop elements), it counts as on screen regardless of which app is active.

### Native fullscreen is not a departure

Picture-in-picture for a video that fills the fullscreen element ends the fullscreen, so a window that macOS is moving into fullscreen must not count as gone. While it moves, macOS reports it covered and on another Space, and still covered for a moment after the transition ends, for no fixed time. So:

- While the transition runs (`BrowserStore.isFullscreenTransitioning`), nothing changes.
- After it, a window that was on screen stays on screen until macOS has shown it once. The wait ends early only if the window loses the keyboard, which means that the user left during the animation.
- The same holds when the user leaves a fullscreen video: picture-in-picture opens, Chromium ends the fullscreen, and the native exit that follows does not count as a return.

When an app in another fullscreen Space quits, macOS can activate Shaar or Finder before it shows the window's Space. A window that is visible on the active Space with nothing in front of it counts as on screen, so the automatic window closes without taking the keyboard. One bounded recheck after an activation or Space change, and short repeated checks after a single-display window loses the keyboard, catch windows that macOS reports late.

A page with camera, microphone or screen capture active, such as a Google Meet or Microsoft Teams call, qualifies even without a playing, audible video. Pages that register `enterpictureinpicture` take the same path.

Returning to the page closes a window that Shaar opened automatically. A window the user opened stays open. Back to Tab selects the owning tab and Space. Private tabs keep their own activation path.

## Setting

The setting is per site (lowercased http or https host) and per profile, on by default, and stored in preferences. `BrowserStore.automaticPictureInPictureAllowed(for:profileID:)` and `setAutomaticPictureInPicture(_:for:profileID:)` are the shared API for site controls. When a site is off, Shaar does not open the window and the page script withholds the page's `enterpictureinpicture` handler from Chromium, which turns off Chromium's automatic picture-in-picture for that page as well.

## Eligibility and scope

Muted, zero-volume, paused and audio-only media do not qualify. The automatic request goes to the document that owns the playing video, so it covers players in cross-origin iframes as well as main-frame videos. `scripts/test-fullscreen.py` checks both; see [[HTML5_Fullscreen_Video]].

## Request ownership

Each automatic request belongs to one document of one tab:

- Quick tab switches can race the reply to an earlier request. One accepted request owns the window; a later request that the page rejects settles only its own attempt and does not clear the earlier ownership.
- Manually opened windows are independent of automatic ownership.
- Ownership ends when the window closes, the document navigates or the tab is removed. A manual window that opens while an automatic request is still waiting for its window event cannot inherit that request, because the wait is bounded (11 seconds).
- The hold on tab activation while a window opens is bounded as well (400 ms fallback), so a slow or failed request cannot block the tab switch.

## Engine behavior

The engine polls picture-in-picture apart from its deadline for a stalled browser thread, and Chromium reports the native window state as soon as it changes. Shaar keeps a confirmed automatic request long enough for a paused player to report its window, and drops it on close and navigation.

## Document Picture-in-Picture

`documentPictureInPicture.requestWindow()` opens Chromium's standalone floating window, with its origin bar, Back to Tab and Close.

- The engine turns on Chromium's `DocumentPipStandaloneWindow` feature (`shaar_lifecycle.cc`). Chromium's default window for these documents is a `Browser` window, which Shaar never shows. The feature is off by default upstream, so check it on every Chromium update. Chromium reads a single `--enable-features` switch, so in testing mode the features in `SHAAR_ENGINE_TEST_SWITCHES` join this one (patch 0079) instead of being rejected as an attempt to replace it.
- Back to Tab, and `window.focus()` from the page, send a tab `activationRequested` event. The bridge delivers it to `onTabActivationRequest`, the same path the video window uses. For a private tab the bridge calls `onPrivateTabActivationRequest`, which selects the tab in its private window. The window comes forward for Back to Tab only (see [[Native_Window_Ownership]]).
- Chromium keeps one picture-in-picture window at a time. While a document window is open, the engine refuses `SHAAR_OP_MEDIA_ENTER_PIP` with `SHAAR_CONFLICT`, so an automatic video request cannot close it.
- A tab with a document window stays awake.

## Verification

`AutoPictureInPictureTests` and `SiteSettingKeyTests` cover state and host-key normalization, and `WindowPresenceTests` covers when a window has left. `MediaSessionProbe` checks tab and Space departure and return, per-site opt-out, rapid tab switches and engine picture-in-picture events against silent loopback media, and compares the fixture video, Chromium's report and the native controls. These checks use controlled pages. Physical multi-display transitions, a visible system picture-in-picture panel and signed-in streaming or meeting services are not covered. The visible per-site toggle lives in [[Site_Control_Center]].

Related: [[Media_Playback]], [[Picture_In_Picture_Controls]], [[Profile_Space_Isolation]], [[Media_Consent]].
