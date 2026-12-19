# HTML5 fullscreen video

When a page requests element fullscreen, as a video player on YouTube or X does, Shaar shows the page edge to edge. It hides the sidebar and top chrome, and it uses native macOS fullscreen where that is safe.

## Engine event

Engine 56 (#3767) bridges Chromium's `WebContentsObserver::DidToggleFullscreenModeForTab` in `shaar_windows_tabs_lifecycle.cc`. It emits a tab event of kind `fullscreen` with an `active` flag. `BrowserEngine` forwards it to `BrowserStore.receiveHTMLFullscreen(_:active:)`. Only the selected tab can enter. `syncHTMLFullscreen()` follows selection changes, so switching tabs ends the presented state of the old tab.

## Presentation

`HTMLFullscreenPresentation` is the window delegate that owns the native transition, and `HTMLFullscreenState` is its pure state machine. The browser window hides chrome and removes the page card inset and radius while `BrowserStore.isHTMLFullscreen` is true.

- The page stays in the current AppKit window. Fullscreen creates no new window or tab view (#3775).
- Native entry happens only when this document requested fullscreen. A fullscreen the user started with the window button is never owned, and a manual exit does not bounce back.
- A transition in progress is never interrupted. An exit requested during entry, or an entry during exit, waits for the native completion callback.
- Automatic picture-in-picture ignores the window while a transition runs; see [[Automatic_Picture_In_Picture]] (#3955).
- A rejected toggle is not retried and does not claim a later entry.
- `BrowserStore.exitHTMLFullscreen()` restores trusted chrome immediately when the user dismisses native fullscreen, even when the page ignores its exit request. It then asks the engine to exit fullscreen for the owning tab, after checking that the tab, window and profile still match. Private windows use their own page session.
- Split view shows only the selected pane in fullscreen and keeps the layout.
- Mini and private windows bind the same presentation.

## Shared Space displays

When several displays share one macOS Space (`NSScreen.screensHaveSeparateSpaces` is false), native fullscreen would blank the other displays. Shaar then resizes the existing window to the visible frame of its own display, so video expands on that display only (#3775). It remembers the original frame, restores it exactly once on exit, and defers the restore through minimization or occlusion. If the original display was disconnected during playback, it restores to a reachable frame.

## Verification

- `HTMLFullscreenPresentationTests` covers the state machine: entry and exit races, user-owned fullscreen, failed toggles, shared-Space resize and exact frame restore, and deferred restore after minimization.
- `HTMLFullscreenTests` covers chrome restore, selection changes during restore, split view and active-tab tracking.
- `HTMLFullscreenTests` also checks that a covered window during a transition does not open picture-in-picture, and that one still covered afterwards does.
- `FullscreenProbe` runs in the hidden verification bundle against a loopback fixture. It requires the exact engine candidate (pin and framework digest). It checks a nested player and video that each enter DOM fullscreen and exit through the site, a host exit while the page's exit method is blocked and elements are stacked, one browser entry and exit per session, and renderer and browser fullscreen state staying equal at every transition. It confirms that no native transition, visible window or host frame change happens in the hidden window.

These checks do not cover physical multi-display transitions or signed-in streaming services.

Related: [[Media_Playback]], [[Automatic_Picture_In_Picture]], [[Native_Window_Ownership]], [[Shaar_0.3_Releases]].
