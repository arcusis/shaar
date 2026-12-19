# Automatic picture-in-picture

Introduced in [PR #329](https://github.com/arcusis/shaar/pull/329) and extended in #3766, #3784 and #3787.

## Triggers

When a page with a playing, audible video leaves the screen, Shaar asks the page, with a user gesture, to open Chromium's own video picture-in-picture window for its largest playing video. The request runs before the native selection changes. A page counts as off screen when:

- another tab, Shaar Space or split selection replaces it;
- the macOS Space changes (`NSWorkspace.activeSpaceDidChangeNotification`; Shaar re-checks 150 ms later) or the window is minimized or fully occluded;
- the user switches to another application and Shaar is on a single display, so its window is no longer key.

A native fullscreen transition is not a departure (#3955). macOS moves the window to its own Space, so it can briefly report that it is covered or on another Space. Opening picture-in-picture then would end the fullscreen the page just asked for, because Chromium's `PictureInPictureControllerImpl` exits fullscreen when the video that fills the fullscreen element moves to picture-in-picture. While `BrowserStore.isFullscreenTransitioning` is true, a page that was on screen stays on screen and a page that had left stays away. Shaar checks again 150 ms after the transition ends. The second half matters when the user leaves a fullscreen video: picture-in-picture opens, Chromium ends the fullscreen, and the native exit that follows must not count as a return and close the window (#3961).

With more than one display, losing key status alone does not open a window, because Shaar can still be visible on another screen. `AutoPictureInPicture` makes the decision, and `BrowserEngine.handOffPictureInPicture()` collects the window state through `visiblePagesForAutomaticPictureInPicture` (#3766).

A page with camera, microphone or screen capture active, such as a Google Meet or Microsoft Teams call, qualifies even without a playing, audible video. Pages that register `enterpictureinpicture` use Chromium's own automatic picture-in-picture under its content setting, which the engine allows by default; Shaar does not request a second window for them.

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
- Back to Tab, and `window.focus()` from the page, send a tab `activationRequested` event. The bridge delivers it to `onTabActivationRequest`, the same path the video window uses. Private tabs do not handle it yet, so Back to Tab does not bring a private window forward.
- Chromium keeps one picture-in-picture window at a time. While a document window is open, the engine refuses `SHAAR_OP_MEDIA_ENTER_PIP` with `SHAAR_CONFLICT`, so an automatic video request cannot close it.
- A tab with a document window stays awake.

## Verification

`AutoPictureInPictureTests` and `SiteSettingKeyTests` cover state and host-key normalization. `MediaSessionProbe` checks tab and Space departure and return, per-site opt-out, rapid tab switches and engine picture-in-picture events against silent loopback media, and compares the fixture video, Chromium's report and the native controls. These checks use controlled pages. Physical multi-display transitions, a visible system picture-in-picture panel and signed-in streaming or meeting services are not covered. The visible per-site toggle lives in [[Site_Control_Center]].

Related: [[Media_Playback]], [[Picture_In_Picture_Controls]], [[Profile_Space_Isolation]], [[Media_Consent]], [[Shaar_0.3_Releases]].
