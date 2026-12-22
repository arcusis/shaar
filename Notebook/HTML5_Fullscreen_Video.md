# HTML5 fullscreen video

When a page requests element fullscreen, as a video player on YouTube or X does, Shaar shows the page edge to edge. It hides the sidebar and top chrome, and it uses native macOS fullscreen where that is safe.

## Engine event

Engine 56 (#3767) bridges Chromium's `WebContentsObserver::DidToggleFullscreenModeForTab` in `shaar_windows_tabs_lifecycle.cc`. It emits a tab event of kind `fullscreen` with an `active` flag. `BrowserEngine` forwards it to `BrowserStore.receiveHTMLFullscreen(_:active:)`. Only the selected tab can enter. `syncHTMLFullscreen()` follows selection changes, so switching tabs ends the presented state of the old tab.

## Presentation

`HTMLFullscreenPresentation` is the window delegate that owns the native transition, and `HTMLFullscreenState` is its pure state machine. The browser window hides chrome and removes the page card inset and radius while `BrowserStore.isHTMLFullscreen` is true.

- The page stays in the current AppKit window. Fullscreen creates no new window or tab view (#3775).
- Native entry happens only when this document requested fullscreen. A fullscreen the user started with the window button is never owned, and a manual exit does not bounce back.
- A transition in progress is never interrupted. An exit requested during entry, or an entry during exit, waits for the native completion callback.
- Automatic picture-in-picture ignores the window from the start of a transition until macOS has shown the window again, which is later than the end of the transition; see [[Automatic_Picture_In_Picture]] (#3955).
- A rejected toggle is not retried and does not claim a later entry.
- `BrowserStore.exitHTMLFullscreen()` restores trusted chrome immediately when the user dismisses native fullscreen, even when the page ignores its exit request. It then asks the engine to exit fullscreen for the owning tab, after checking that the tab, window and profile still match. Private windows use their own page session.
- Split view shows only the selected pane in fullscreen and keeps the layout.
- Mini and private windows bind the same presentation.

## Shared Space displays

When several displays share one macOS Space (`NSScreen.screensHaveSeparateSpaces` is false), native fullscreen would blank the other displays. Shaar then resizes the existing window to the visible frame of its own display, so video expands on that display only (#3775). It remembers the original frame, restores it exactly once on exit, and defers the restore through minimization or occlusion. If the original display was disconnected during playback, it restores to a reachable frame.

## Verification

- `HTMLFullscreenPresentationTests` covers the state machine: entry and exit races, user-owned fullscreen, failed toggles, shared-Space resize and exact frame restore, and deferred restore after minimization.
- `HTMLFullscreenTests` covers chrome restore, selection changes during restore, split view and active-tab tracking.
- `HTMLFullscreenTests` also repeats the window reports measured during a real transition: no picture-in-picture opens, however long the window stays covered after the transition, a later departure does open it, and the native exit after leaving a fullscreen video keeps it open.
- `scripts/test-fullscreen.py` (runner `fullscreen`, see [[Engine_Test_Strategy]]) launches the hidden verification bundle twice against loopback pages. It runs in the engine shards when a fullscreen, picture-in-picture or shared engine path changes, and uploads its receipt.
- The `fullscreen` and `public_sites` scenarios of [[Real_Window_Tests]] run the shipping app in a visible window, where macOS reports the real sequence. Hidden launches passed while visible ones still failed (#3955), so a change here needs a real-window run.

### The two launches

`dom` runs `FullscreenProbe`: a nested player and video that each enter DOM fullscreen and exit through the site, a host exit while the page's exit method is blocked and elements are stacked, one browser entry and exit per session, and equal renderer and browser fullscreen state at every step. It confirms that no native transition, visible window or host frame change happens in the hidden window.

`transition` runs `FullscreenTransitionProbe` for #3955. A player `div`, a `video` element and a player in a cross-origin iframe each play an unmuted video with an audio track and ask for fullscreen. The window then gives the reports of a real transition in their measured order, including the one that it is still covered after `NSWindowDidEnterFullScreenNotification`. It becomes visible 14 ms after that report, as measured, or a second after it. Each of the six cases must show that:

- the page and the app stay fullscreen and no picture-in-picture window opens;
- a later departure that lasts does open picture-in-picture. Without this the first check could pass because the video was never eligible;
- that window stays open through the native exit that follows.

Against the code before `WindowPresence`, all six cases lose fullscreen, in three runs of three.

### What is simulated

The page, Chromium, the browser host, its window observers and `HTMLFullscreenPresentation` are real. `SimulatedFullscreenWindow` supplies the AppKit state: visible, key, occlusion, active Space, the fullscreen style mask and the transition itself, with its notifications. The real window is never ordered in and never enters a Space. **A real macOS transition is not covered**: the order comes from one trace on one machine. An earlier version of this simulation made the window visible before the transition ended, so it passed while the shipping app failed (#3955). Check a change here in a real window (#3974) before relying on it.

Chromium refuses fullscreen to a view without focus, and a hidden window is never key. The engine's trusted probe click gives the view focus, but only on `http://127.0.0.1/account/fullscreen`, in a hidden window, with `SHAAR_FULLSCREEN_FRAMEWORK_SHA256` set. A missing variable shows up as a "not granted" error from the page. The iframe case receives the click through capability delegation (`postMessage` with `delegate: 'fullscreen'`), because the trusted click reaches the top page only.

The earlier runner was deleted in #3879 as an unreferenced script. It had never joined the shards, because it needed a release candidate's patch receipt and a hard-coded engine tag. The runner now takes the tag and framework digest from the bundle, and the probe accepts engine 58 or later, the first that keeps a page's fullscreen inside the hidden window.

These checks also do not cover physical multi-display transitions or signed-in streaming services.

Related: [[Media_Playback]], [[Automatic_Picture_In_Picture]], [[Native_Window_Ownership]], [[Shaar_0.3_Releases]].
