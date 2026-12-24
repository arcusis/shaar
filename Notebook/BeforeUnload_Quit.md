# Quitting with a page that asks before it unloads

Issue #3930, engine 65, ABI minor 23.

Through engine 64 a quit could never show a page's "Leave this page?" prompt. `shaar_engine_request_quit` marks the engine as quitting first, and from then on the tab registry reports no regular tabs. The JavaScript dialog manager could therefore not bind the beforeunload request to its tab and answered Stay itself. Chromium cancelled the close and the engine emitted `engine.quitCancelled` about a millisecond after the quit started. To the user, Cmd-Q, the Dock's Quit and a quit Apple event did nothing.

## Engine 65

- `FindTabOfLeavingPage` finds a live tab even while a quit runs, also in a private window, but not while its window closes. The beforeunload request and its reply use it; every other dialog still uses `FindRegularTab`, which refuses tabs during a quit. A background tab is found the same way as the selected one.
- The question of a private page and its dismissal name the private session. Only that session may answer. Alerts and the other dialogs of private pages are still suppressed.
- A window that has begun to close never opens again, so no page may stay in it. `shaar_window_close` answers Leave for the questions of that window that are still open, and a page that asks later leaves without a question. The app therefore asks the pages first and closes the window after the last Leave.
- The prompt reaches the host as the usual `javascriptDialogRequested` with `dialogType` `beforeUnload`. Leave lets the quit go on. Stay makes Chromium cancel the close, and the engine emits `engine.quitCancelled`.
- A prompt answered through DevTools (`Page.handleJavaScriptDialog`) reaches Chromium without the host. Through engine 66 the dialog manager did not implement `HandleJavaScriptDialog`, so the host sheet stayed open for two minutes and refused extension popups (#3941). Engine 67 fixes it in two parts. The manager's `HandleJavaScriptDialog` closes that page's prompts with the DevTools answer and emits `javascriptDialogDismissed`. Patch 0187 makes DevTools call Shaar's manager: `PageHandler::HandleJavaScriptDialog` asks the WebContents delegate for its manager, which is Chromium's hidden browser, while patch 0085 only routes running dialogs to Shaar's manager.
- `shaar_engine_request_quit_with_options(engine, options, error)` is new in minor 23. `SHAAR_QUIT_SKIP_BEFORE_UNLOAD` answers Leave for every beforeunload prompt of that quit, including ones the host already shows. It is for a quit the user already confirmed, like an update relaunch. Unknown bits return `SHAAR_INVALID_ARGUMENT`. A call during a running quit returns `SHAAR_SHUTTING_DOWN` but still applies the skip.

## App

- `JavaScriptDialogRequest.matches` binds a beforeunload request to its live tab and profile without requiring the selected Space, because a quit asks pages in every Space.
- When the prompt arrives during a quit in a visible host, the app comes forward with the tab's window, and the page that asks comes to the front there with its Space, because the prompt names only the site. `reconcile` stands still during a quit, so the app tells the engine itself to show the page. After Stay the page stays in front; after Leave the next start shows the page that was in front before.
- Leave takes no yes in its first half second, here and when a tab or a window closes. The window gets the keyboard, and Return can be meant for the text that somebody was just typing.
- The bridge's `_exit(0)` fail-safe for Cmd-Q waits while a beforeunload prompt is unanswered. Chromium asks every page before it ends the first tab, reports none of that, and needs about a second for a page that hangs. In that time the fail-safe takes 3.5 s and one more for each open page, at most 30 s. With 3.5 s alone, 0.3.4 ended with 300 pages before the page with typed text could ask. From the first tab that ends it takes 3.5 s from one event to the next. It measures only time in which nothing happens: Leave starts it anew, and so does an answer that reached Chromium without the host. Stay stops it at once, because `engine.quitCancelled` arrives a moment later. Before that, a Stay shortly before the 3.5 s were over ended the app all the same.
- `-[ARCChromiumRuntime quitWithoutBeforeUnloadPrompts]` quits with the skip option. It returns NO, with nothing done, on engines before minor 23; the caller then uses `quit`. Shaar's update sheet uses it for Install and Relaunch (#3917); see [[Sparkle_Relaunch_Probe]].

## Closing one window

The engine asks the pages of a quit, not those of a window. `shaar_window_close` marks the window as closing first, and `FindBeforeUnloadTab` skips such a window, so a page's question is never shown and the engine answers Stay itself (read in the layer of engine 71). The close button had no delegate that could refuse, so the window went away at once.

The app therefore ends the pages before the engine hears about the window. `closeWindow` (`BrowserEngineWindowClose.swift`, for private windows too) serves Shift-Command-W, the menu, Command-W in an empty window and the close button, which passes `windowShouldClose`:

- The page in front, or all pages of a Split View, end first and alone, each as if its tab were closed. When nobody there wants to stay, the window leaves the screen, and after a tenth of a second the others follow, one in each turn of the main thread.
- That pause is for macOS, which takes a window away only when the main thread comes to rest. Without it the window stayed until the last page had ended: 1.5 seconds with 100 pages and 7 seconds with 300 on a hosted Mac.
- One in each turn, because a call to the engine takes time: told in one go, 300 pages held the window on a hosted Mac for six seconds. That is about 11 ms for each page with 100 pages and 20 ms with 300, worked out from the times of a run and not measured by itself. A page that does not listen for its end is taken down inside its call.
- While a page asks, no other page is told. After Stay those pages are as before.
- The session keeps the tabs, so the closed window can be opened again with all of them and with the same page in front.
- A page that asks comes to the front with its question. A window that has left the screen comes back with it.
- A sheet makes its window the one with the keyboard, also when that window was only ordered to the front (seen in a real window: a typed Return answered Leave). When another window has the keyboard, the window therefore comes back with a notice, and the question begins when the user goes to it. Besides, Leave takes no yes in its first half second.
- One Stay keeps the window, refuses the other open questions and keeps their pages.
- The engine shows at most eight questions at a time and answers Stay to the ninth without a word. The pages that are left are told again once the open questions are answered.
- A page that hangs or crashes does not hold the window. Chromium 157 ends a hanging page itself after half a second, except a page with a `beforeunload` handler while developer tools are attached to it. When nothing ends for three seconds and nobody is asked, the app therefore asks the pages that it has not told yet, and after that closes the window.
- For the user a window that has left the screen is closed (`hasLeftScreen`). The Dock, a link from another app and an agent do not get it, Reopen Last Closed Window brings it back, and it stays closed when the app quits before its last page has ended. A fullscreen window, a private window and one that an agent closes stay on the screen until all pages have ended.
- A quit does not go this way. The engine asks every page itself, see above. A question that waits for the keyboard begins when the app is told to quit, because a quit waits for every answer.

One thing cannot be right without the engine: a page that has nothing to ask ends before a page behind it says Stay. Its tab stays and loads again, but its scroll position and whatever else it held are gone.

### Wish for the next engine

A way to ask all pages of one window first and to close only after every page answered Leave, as the quit does for all windows. In Chromium 157 `UnloadController::RunBeforeUnloadForShutdown` asks the pages of one browser without closing any, and `ResetBeforeUnloadForShutdown` takes that back. A Shaar window has one hidden browser for each profile, so the engine would ask them one after the other and remember for each window how far it is. `shaar_window_close` would mark the window as closing only after the last answer, `FindBeforeUnloadTab` would then need no change, and a Stay would be reported with an event like `engine.quitCancelled`, but with the window's id. The app then needs neither the order of pages nor a memory of ended tabs. The last page would also end earlier. 0.3.4 closed all pages of a window with one call to the engine, and there the last of 300 was told to end after 3 to 6 seconds. Told one by one it is 6 to 11 seconds, although the window is gone long before.

## Which pages can ask

Every page: also a local file, a page of an extension, `blob:`, `data:` and `about:` pages, and a website whose address is longer than 4096 bytes. Up to 0.3.4 `JavaScriptDialogRequest` took only websites with a shorter address, and the others got Stay without a question, so their tabs could not be closed and Shaar could not quit. Where there is no site name, the sheet says "This page may have unsaved changes." Alert, confirm and prompt still come from websites only.

## Moving a tab, and changing its Space

A tab that moves to another window loads its page again there, so the page here ends and can ask first. Until 0.3.4 the tab left the list of its window before the engine heard about it. The question then belonged to no tab, the app answered Stay without showing it, and the page ran on where nobody could reach it. The new window waited for it, and because the page answered Stay to every quit as well, Shaar could only be forced to quit.

`BrowserEngine.leavePages` ends the pages while their tabs are still in the list. `BrowserWorkspaceStore` changes the lists afterwards:

- A tab moves to another window, by hand or by an agent, when its page has ended. After Stay it is where it was, with its text.
- A Space gets another profile when all its pages have ended, in every window. One Stay keeps the profile, and the pages that ended load again.
- A page that asks comes to the front with its question, and so does its window. An agent that moves a tab gets the question itself, as when it closes one.
- When a page neither ends nor asks for `windowClosePatience`, the tab stays and the window to which it should move says so. If the page ends after all, its tab stays in the list and loads again.
- The pages of a deleted Space get Leave without a question, because the user has confirmed that the Space goes with its tabs.

When another page of the Space opens while one asks, it has to leave too, before any of them opens again. Otherwise each round opens the pages of the one before, and the Space never gets its profile.

A question that cannot be shown gets Leave, never Stay: the tab is in no list of its window, or the app does not know the window or the tab. The text of such a page cannot be reached any more. After Stay nobody could close the page, and it would cancel every quit. The fail-safe cannot do this: a Stay is an answer, so the quit is cancelled and not stalled.

## Verification

`scripts/test-beforeunload-quit.py` (registry runner `beforeunload-quit`) launches the hidden host once per case: routes `cmd-q`, `dock` (`NSApp.terminate`, which the Dock's Quit reaches) and `apple-event` (a `kAEQuitApplication` event sent to the app's own process), with the asking page selected or in a background tab, in English and Hebrew. The page gets user activation from a trusted click. The probe answers the first prompt Stay, which must cancel the quit and keep the page, and the second Leave, which must end the engine loop with the tab still in the saved workspace. It records the localized title and buttons and renders the sheet offscreen. The fail-safe timer is off in testing mode, so the probe does not cover it; `test_beforeunload_quit_source.py` checks its source.

Related: [[Quit_Exit_Verification]], [[Engine_ABI_Conventions]], [[Engine_Source_Build]].
