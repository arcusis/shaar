# Quitting with a page that asks before it unloads

Issue #3930, engine 65, ABI minor 23.

Through engine 64 a quit could never show a page's "Leave this page?" prompt. `shaar_engine_request_quit` marks the engine as quitting first, and from then on the tab registry reports no regular tabs. The JavaScript dialog manager could therefore not bind the beforeunload request to its tab and answered Stay itself. Chromium cancelled the close and the engine emitted `engine.quitCancelled` about a millisecond after the quit started. To the user, Cmd-Q, the Dock's Quit and a quit Apple event did nothing.

## Engine 65

- `FindBeforeUnloadTab` finds a live regular tab even while a quit runs. The beforeunload request and its reply use it; every other dialog still uses `FindRegularTab`, which refuses tabs during a quit. A background tab is found the same way as the selected one.
- The prompt reaches the host as the usual `javascriptDialogRequested` with `dialogType` `beforeUnload`. Leave lets the quit go on. Stay makes Chromium cancel the close, and the engine emits `engine.quitCancelled`.
- A prompt answered through DevTools (`Page.handleJavaScriptDialog`) reaches Chromium without the host. Through engine 66 the dialog manager did not implement `HandleJavaScriptDialog`, so the host sheet stayed open for two minutes and refused extension popups (#3941). Engine 67 fixes it in two parts. The manager's `HandleJavaScriptDialog` closes that page's prompts with the DevTools answer and emits `javascriptDialogDismissed`. Patch 0187 makes DevTools call Shaar's manager: `PageHandler::HandleJavaScriptDialog` asks the WebContents delegate for its manager, which is Chromium's hidden browser, while patch 0085 only routes running dialogs to Shaar's manager.
- `shaar_engine_request_quit_with_options(engine, options, error)` is new in minor 23. `SHAAR_QUIT_SKIP_BEFORE_UNLOAD` answers Leave for every beforeunload prompt of that quit, including ones the host already shows. It is for a quit the user already confirmed, like an update relaunch. Unknown bits return `SHAAR_INVALID_ARGUMENT`. A call during a running quit returns `SHAAR_SHUTTING_DOWN` but still applies the skip.

## App

- `JavaScriptDialogRequest.matches` binds a beforeunload request to its live tab and profile without requiring the selected Space, because a quit asks pages in every Space.
- When the prompt arrives during a quit in a visible host, the app comes forward with the tab's window.
- The bridge's 3.5 s `_exit(0)` fail-safe for Cmd-Q waits while a beforeunload prompt is unanswered. It measures only time in which nothing happens: Leave starts it anew, and so does an answer that reached Chromium without the host. Stay stops it at once, because `engine.quitCancelled` arrives a moment later. Before that, a Stay shortly before the 3.5 s were over ended the app all the same.
- `-[ARCChromiumRuntime quitWithoutBeforeUnloadPrompts]` quits with the skip option. It returns NO, with nothing done, on engines before minor 23; the caller then uses `quit`. Shaar's update sheet uses it for Install and Relaunch (#3917); see [[Sparkle_Relaunch_Probe]].

## Verification

`scripts/test-beforeunload-quit.py` (registry runner `beforeunload-quit`) launches the hidden host once per case: routes `cmd-q`, `dock` (`NSApp.terminate`, which the Dock's Quit reaches) and `apple-event` (a `kAEQuitApplication` event sent to the app's own process), with the asking page selected or in a background tab, in English and Hebrew. The page gets user activation from a trusted click. The probe answers the first prompt Stay, which must cancel the quit and keep the page, and the second Leave, which must end the engine loop with the tab still in the saved workspace. It records the localized title and buttons and renders the sheet offscreen. The fail-safe timer is off in testing mode, so the probe does not cover it; `test_beforeunload_quit_source.py` checks its source.

Related: [[Quit_Exit_Verification]], [[Engine_ABI_Conventions]], [[Engine_Source_Build]].
