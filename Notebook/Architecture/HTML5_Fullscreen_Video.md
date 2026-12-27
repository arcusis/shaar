# HTML5 fullscreen video

When a page requests element fullscreen, as a video player on YouTube or X does, Shaar shows the page edge to edge. It hides the sidebar and top chrome, and it uses native macOS fullscreen where that is safe.

## Engine event

The engine bridges Chromium's `WebContentsObserver::DidToggleFullscreenModeForTab` in `shaar_windows_tabs_lifecycle.cc`. It emits a tab event of kind `fullscreen` with an `active` flag. `BrowserEngine` forwards it to `BrowserStore.receiveHTMLFullscreen(_:active:)`. Only the selected tab can enter, or the page in another pane of its Split View while no page fills the screen: its pane is selected then, because the click that opens fullscreen selects it only when the button is up (#4127; the engine allows it from ABI minor 33 on). `syncHTMLFullscreen()` follows selection changes, so switching tabs ends the presented state of the old tab.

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

## A window of its own

With the hidden setting `separateFullscreenWindow` (off by default, read when a browser window opens) the page gets a fullscreen window of its own, and the browser window keeps its size, place and Space (#4094). It needs an engine with ABI 1.30, which decides whether a page is visible by the window that its view is in. An older engine keeps the presentation above. Regular and Mini windows have it.

- `HTMLFullscreenPresenting` is the protocol of both ways. `HTMLFullscreenWindowController` moves the page and talks to macOS; `HTMLFullscreenWindowState` decides, without AppKit.
- `FullscreenPageWindows` opens the window for one browser or Mini window and passes its reports to that window's engine.
- The window comes from the engine (`createWindowID`), without a tab, so it is no browser window and is never saved. In a plain `NSWindow` the engine hides the page.
- `ChromiumPageContainerView.lend` moves the page view. Until `returnPage`, no other container can mount it, so an update of the browser window cannot take it back. Do not activate a lent tab: the engine then puts its view into the browser window at once.
- Entry: order the window in where the page is, move the page in the same turn, then start native fullscreen. The page is in a visible window at every moment.
- Exit: the page stays in its window during the animation, then waits up to half a second until macOS draws the browser window. If the fullscreen Space is not in front, there is no animation, because it would pull the user back.
- A browser window that is already fullscreen keeps the page, as before.
- Close commands, the close button and the green button end the fullscreen and keep the tab. Page commands work in the fullscreen window. Every other command ends the fullscreen first and runs once the page is back. While it waits, a page that asks for fullscreen again is refused, so it can neither hold the command up nor cover what the command shows. A sheet on the browser window also ends it. A Mini window has no page commands, so only the close commands and Exit Full Screen work there.
- `isHTMLFullscreen` means that the page is fullscreen. `htmlFullscreenFillsWindow` means that it covers the browser window, and only that hides the sidebar and toolbar. A placeholder with an exit button takes the page's place.
- `WindowPresence` reads the window that shows the page.
- Leaving fullscreen is not leaving the page, whichever way it ends. All ways out go through `returnPage`, and `transitioning` stays true until it is done. In between, the page's window has lost the keyboard, the browser window does not have it yet, and the page's window is still in front, which looks like a departure.
- The page also returns while another app is in front, because the engine ends the fullscreen of a video that floats. After a swipe to another app, the floating video then had the keyboard of the app in nine rounds of nine in real windows, and in no other departure. Chromium shows the video's controls while it has the keyboard, so the video was dark all the time. The likely reason: when the window that was used last closes, macOS chooses the next one among those on the Space in front, and there that was only the video. `returnPage` therefore makes the browser window the next one first. It does not order that window in front, which would cover the other app.
- Turning to the browser window is a return and not a departure. A page whose video would float comes back there and leaves fullscreen, and no floating video opens. A page without such a video stays in its window, and the browser window shows the placeholder. macOS reports a change of Space in parts, so the state waits up to one second while the place is unclear, and `WindowPresence` decides nothing until then. Turning to anything else is a departure, as for any window.
- When Shaar asks for picture-in-picture, it ends the page's fullscreen first. The request waits for the native exit, the browser window to be drawn on its Space and the page to move back. If the user has already left the fullscreen Space or the displays share a Space, the page can move back without an animation. Losing the tab or window, cancelling the request or reaching a transition limit without a safe Space drops the request. A return to the page cancels automatic picture-in-picture.
- A site's own video button goes straight to Chromium. Engine 73 reports the video window after creating it. Shaar hides it from that report until the page returns, then lets it float over the new Space without taking the keyboard. This cannot rule out a frame before the report.
- With keyboard lock, the first plain Escape goes to the page. The native hint at the top switches to “Press Esc again to exit full screen” and VoiceOver announces it. A second press leaves fullscreen. Holding the key does not count as a second press. Leaving the window resets the hint. Shaar checks the focused Chromium view's live lock because a site permission alone cannot tell whether the page holds it. If the engine lacks the flag, Chromium handles Escape as usual.

## Shared Space displays

When several displays share one macOS Space (`NSScreen.screensHaveSeparateSpaces` is false), native fullscreen would blank the other displays. Shaar then resizes the existing window to the visible frame of its own display, so video expands on that display only (#3775). It remembers the original frame, restores it exactly once on exit, and defers the restore through minimization or occlusion. If the original display was disconnected during playback, it restores to a reachable frame.

## Verification

- `HTMLFullscreenPresentationTests` covers the state machine: entry and exit races, user-owned fullscreen, failed toggles, shared-Space resize and exact frame restore, and deferred restore after minimization.
- `HTMLFullscreenWindowStateTests`, `HTMLFullscreenWindowControllerTests`, `HTMLFullscreenWindowHostTests` and `ChromiumPageLendingTests` cover the page's own window: decisions, windows and delegate calls, commands, and who owns the view.
- `HTMLFullscreenTests` covers chrome restore, selection changes during restore, split view and active-tab tracking.
- `HTMLFullscreenTests` also repeats the window reports measured during a real transition: no picture-in-picture opens, however long the window stays covered after the transition, a later departure does open it, and the native exit after leaving a fullscreen video keeps it open.
- `scripts/test-fullscreen.py` (runner `fullscreen`, see [[Engine_Test_Strategy]]) launches the hidden verification bundle five times against loopback pages. It runs in the engine shards when a fullscreen, picture-in-picture or shared engine path changes, and uploads its receipt.
- The `fullscreen` and `public_sites` scenarios of [[Real_Window_Tests]] run the shipping app in a visible window, where macOS reports the real sequence. Hidden launches passed while visible ones still failed (#3955), so a change here needs a real-window run.

### The five launches

`dom` runs `FullscreenProbe`: a nested player and video that each enter DOM fullscreen and exit through the site, a host exit while the page's exit method is blocked and elements are stacked, one browser entry and exit per session, and equal renderer and browser fullscreen state at every step. It confirms that no native transition, visible window or host frame change happens in the hidden window.

`transition` runs `FullscreenTransitionProbe` for #3955. A player `div`, a `video` element and a player in a cross-origin iframe each play an unmuted video with an audio track and ask for fullscreen. The window then gives the reports of a real transition in their measured order, including the one that it is still covered after `NSWindowDidEnterFullScreenNotification`. It becomes visible 14 ms after that report, as measured, or a second after it. Each of the six cases must show that:

- the page and the app stay fullscreen and no picture-in-picture window opens;
- a later departure that lasts does open picture-in-picture. Without this the first check could pass because the video was never eligible;
- that window stays open through the native exit that follows.

`window` repeats `transition` with the page in its own window (#4094). While that window is fullscreen, the browser window is on another Space. Each case must also show that the page keeps its document, is visible in its window and returns, and that the browser window neither enters fullscreen nor changes its frame. Then each player turns to the browser window, which macOS draws 400 ms after the change of Space: the page comes back, keeps its document and opens no picture-in-picture. It needs an engine with ABI 1.30.

`mini` is the same as `window`, from a Mini window.

`private` moves the page of a private window. The engine lets no test act as the user in a private page, so the app starts this fullscreen and the page never asks for it: the page's own request, playback and commands from the keyboard need a real window. Shown is that the engine's view goes to the other window with its document, stays there while it is covered and after the turn to the browser window, and returns. Closing the private window meanwhile closes the page's window and releases the private context.

### Before the separate window can be on by default

Hidden windows prove the decisions, not what macOS does. `separateFullscreenWindow` stays off until these scenarios pass in real windows on a hosted Mac (#3974). The scenario `own_fullscreen_window` of [[Real_Window_Tests]] covers 1 to 5 and 13, one key of 7, Command-L and Command-T of 8, the fullscreen browser window of 9, the split of 11 and quitting in 12. Still open are 6 (macOS did not take two quick swipes), 10 and the rest of 7, 8, 9, 11 and 12, and also a real trackpad and a real streaming site. Use a site player, a plain `video` element and a player in a cross-origin iframe where that makes a difference.

1. Enter and leave with the site's button, Escape, the green button and Command-W. The tab stays, the browser window keeps its frame and Space, and the playback time never stands still.
2. Enter and leave 50 times. No window is left over, and the page never reports that it is hidden.
3. Swipe from the page to the browser window. No floating video window appears, not even for a moment, so record every window during the swipe. The page plays in the browser window and has the keyboard.
4. Swipe there with a page without video. It stays fullscreen, and the placeholder and its button work.
5. Swipe or switch to another app. The video floats once. Turning to the browser window closes it.
6. Swipe away and back to the page before the Space settles. The page stays fullscreen and nothing floats.
7. Type and use the arrow keys, Space and page shortcuts in the page's window, then in the browser window after the return.
8. Use commands of the browser window (new tab, address, settings) and answer a question of a page while the page is fullscreen.
9. Start from a browser window that is already fullscreen, a covered one and a minimized one.
10. Use two displays, with separate Spaces and with a shared Space, and remove a display during playback.
11. Use a page in a split and one with docked developer tools.
12. Close the browser window and quit the app while the page is fullscreen. The next start restores the browser window only.
13. Let the page or the engine open picture-in-picture by itself while the page is fullscreen. Repeat with Shaar's automatic request. Record the transition and check that the video floats on the destination Space without taking focus. Close the tab and each window during the wait.
14. On a page that locks Escape, check that the page receives the first press, the hint appears and VoiceOver announces it in English and Hebrew, and a second press leaves fullscreen. Repeat with Reduce Motion, a held key and a change of focus. Check ordinary Escape on a page without keyboard lock.

Every other kind of window repeats 1, 3, 5, 8 and 12 once it has the separate window.

Keep `separateFullscreenWindow` off by default until these checks pass on physical hardware. The updated checks in 13 and 14 still need that run (#4094).

### What is simulated

The page, Chromium, the browser host, its window observers and `HTMLFullscreenPresentation` are real. `SimulatedFullscreenWindow` supplies the AppKit state: visible, key, occlusion, active Space, the fullscreen style mask and the transition itself, with its notifications. The real window is never ordered in and never enters a Space. **A real macOS transition is not covered**: the order comes from one trace on one machine. Check a change here in a real window (#3974) before relying on it. The keyboard, the real animation and real Spaces are not covered for the page's own window either.

`orderedInWindows` counts simulated windows that AppKit really ordered in. The window server's list alone is not enough: on a locked Mac it stays empty, and `makeKeyAndOrderFront` gets past the guard on `orderWindow:relativeTo:`.

Chromium refuses fullscreen to a view without focus, and a hidden window is never key. The engine's trusted probe click gives the view focus, but only on `http://127.0.0.1/account/fullscreen`, in a hidden window, with `SHAAR_FULLSCREEN_FRAMEWORK_SHA256` set. A missing variable shows up as a "not granted" error from the page. The iframe case receives the click through capability delegation (`postMessage` with `delegate: 'fullscreen'`), because the trusted click reaches the top page only.

These checks also do not cover physical multi-display transitions or signed-in streaming services.

Related: [[Media_Playback]], [[Automatic_Picture_In_Picture]], [[Native_Window_Ownership]].
