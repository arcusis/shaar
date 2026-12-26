# Shutdown and beforeunload consent

Command-Q (Cmd-Q), Dock Quit and a quit Apple event must honor `beforeunload` handlers in every Space, including background tabs and private windows.

## Engine protocol

- `FindTabOfLeavingPage` resolves the requesting tab during shutdown. Suppress other dialogs and private alerts. Private prompts carry a session ID and accept replies only from that session.
- `javascriptDialogRequested` with `dialogType` set to `beforeUnload` requires a decision. Leave continues shutdown. Stay cancels it and emits `engine.quitCancelled`. A DevTools response emits `javascriptDialogDismissed` (patch `0187`).
- Once window closure begins it cannot be reversed. `shaar_window_close` answers Leave for outstanding and subsequent prompts. Resolve all pages before calling it.
- For an explicitly confirmed quit, `shaar_engine_request_quit_with_options` accepts `SHAAR_QUIT_SKIP_BEFORE_UNLOAD` to answer Leave automatically. Install and Relaunch uses `-[ARCChromiumRuntime quitWithoutBeforeUnloadPrompts]` through the update sheet. See [[Sparkle_Relaunch_Probe]].

## Presentation and timeout

`JavaScriptDialogRequest.matches` binds the request to the live tab and Profile independently of Space selection. A visible host activates the window, Space and page because the sheet names only the site. Since `reconcile` pauses during quit, the host updates engine visibility directly. Stay retains that selection. After Leave, the next launch restores the original selection.

Disable Leave for the first half second on tab, window and application closure. This prevents an in-flight Return keystroke from confirming the prompt as focus transfers.

The bridge suspends the Cmd-Q `_exit(0)` watchdog while a prompt awaits a response. Chromium checks every page before reporting the first closure. An unresponsive page can consume about a second without progress events. Allow 3.5 s plus one second per open page, capped at 30 s, then 3.5 s between events after the first closure. Leave or an external response resets the timer. Stay stops it immediately, before `engine.quitCancelled` arrives.

## Closing one window

Chromium’s application quit path checks every page. For individual windows the app must close pages before requesting engine window closure to avoid an implicit Stay. `BrowserEngine.closeWindow` handles Shift-Command-W, the menu, Command-W in an empty window and the close button.

1. Order a regular window out before calling Chromium and log the WindowServer number and system uptime under `window-close`. Fullscreen, private and agent-closed windows stay visible. Close the selected page or Split View panes first, then request one background page per main queue turn. Pause for questions. Preserve the session’s tabs and selection for reopening. Pages that already ended reload after Stay and lose their in-memory state.
2. Bring the window back for a prompt. If another window has the keyboard, show a notice and defer the sheet until the user returns. Quit needs every answer and shows waiting questions immediately. Stay retains the window, rejects other outstanding prompts and preserves those pages. Chromium allows eight simultaneous prompts and silently answers Stay to the ninth. Retry outstanding pages after active prompts resolve.
3. Chromium 157 can end a hanging page itself after half a second. In run 51950528667 a page with a `beforeunload` handler stayed silent both with and without the developer tools window open. After three seconds without an answer Shaar asks any remaining pages. Once every page has been asked, two consecutive quiet intervals bring up a warning. Closing requires an explicit click. Escape cancels and Return cannot discard changes. A late question from a page replaces the warning, and an answer to the old warning has no effect. The hidden popup probe and the visible `close_window_question` case exercise a four-second handler with developer tools attached.

While a window is offscreen, the Dock, external links and agents skip it. Reopen Last Closed Window can restore it while pages are ending. Quitting during teardown still records it as closed.

## Eligible documents

Local files, extensions, `blob:`, `data:`, `about:` and very long URLs can all request confirmation. Without a site name the sheet reads “This page may have unsaved changes.” Standard alert, confirm and prompt dialogs remain website-only.

## Tab transfers and Profile changes

`BrowserEngine.leavePages` closes documents before `BrowserWorkspaceStore` mutates tab lists. A cross-window move reloads the page at its destination. Stay preserves the original tab and unsaved text. Bring the requesting window and page forward for interactive moves. Agent moves route prompts to the agent as for tab closure.

- If no response or closure arrives within `windowClosePatience`, retain the source tab and report the failure in the destination window. A late closure reloads the source tab.
- A Space can switch Profiles only after all its pages in every window have closed. Include pages opened during confirmation before reopening any documents to prevent a reload loop. Stay preserves the Profile and reloads pages already closed.
- Deleting a Space includes explicit confirmation of tab removal. Its pages receive Leave without a second prompt.
- If the app cannot locate the tab or window or the tab is absent from the window’s lists, answer Leave. The document is unreachable and Stay would cancel every future quit. The watchdog cannot recover from a completed cancellation.

## Verification

`scripts/test-beforeunload-quit.py` (registry runner `beforeunload-quit`) launches the hidden host once per case: routes `cmd-q`, `dock` (`NSApp.terminate`, which the Dock's Quit reaches) and `apple-event` (a `kAEQuitApplication` event sent to the app's own process), with the asking page selected or in a background tab, in English and Hebrew. The page gets user activation from a trusted click.

The probe answers the first prompt Stay, which must cancel the quit and keep the page, and the second Leave, which must end the engine loop with the tab still in the saved workspace. It records the localized title and buttons and renders the sheet offscreen. The fail-safe timer is off in testing mode, so the probe does not cover it; `test_beforeunload_quit_source.py` checks its source.

Related: [[Quit_Exit_Verification]], [[Engine_ABI_Conventions]], [[Engine_Layer]].
