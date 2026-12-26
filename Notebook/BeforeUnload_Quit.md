# Quitting with a page that asks before it unloads

Cmd-Q, Quit in the Dock and a quit Apple event ask every page that wants to, also a background tab and a page of a private window, before the engine ends.

## Engine

- The layer finds the tab of a leaving page also while a quit runs (`FindTabOfLeavingPage`). Every other dialog is refused during a quit, and alerts of private pages stay suppressed. The question of a private page names its session, and only that session may answer.
- The question arrives as `javascriptDialogRequested` with `dialogType` `beforeUnload`. Leave lets the quit go on. Stay makes Chromium cancel it, and the engine sends `engine.quitCancelled`.
- A question answered through DevTools reaches the app as `javascriptDialogDismissed` (patch `0187`).
- A window that has begun to close never opens again, so `shaar_window_close` answers Leave for its open and later questions. The app therefore asks the pages first and closes the window after the last Leave.
- `shaar_engine_request_quit_with_options` with `SHAAR_QUIT_SKIP_BEFORE_UNLOAD` answers Leave for every question of that quit. It is for a quit that the user already confirmed, such as an update.

## App

- `JavaScriptDialogRequest.matches` binds a beforeunload request to its live tab and profile without requiring the selected Space, because a quit asks pages in every Space.
- When the prompt arrives during a quit in a visible host, the app comes forward with the tab's window, and the page that asks comes to the front there with its Space, because the prompt names only the site. `reconcile` stands still during a quit, so the app tells the engine itself to show the page. After Stay the page stays in front; after Leave the next start shows the page that was in front before.
- Leave takes no yes in its first half second, here and when a tab or a window closes. The window gets the keyboard, and Return can be meant for the text that somebody was just typing.
- The bridge's `_exit(0)` fail-safe for Cmd-Q waits while a beforeunload prompt is unanswered. Chromium asks every page before it ends the first tab, reports none of that, and needs about a second for a page that hangs. In that time the fail-safe takes 3.5 s and one more for each open page, at most 30 s. From the first tab that ends it takes 3.5 s from one event to the next. It measures only time in which nothing happens: Leave starts it anew, and so does an answer that reached Chromium without the host. Stay stops it at once, because `engine.quitCancelled` arrives a moment later.
- `-[ARCChromiumRuntime quitWithoutBeforeUnloadPrompts]` quits with the skip option. Shaar's update sheet uses it for Install and Relaunch; see [[Sparkle_Relaunch_Probe]].

## Closing one window

The engine asks the pages of a quit, not those of a window, and answers Stay for a window that is closing. The app therefore ends the pages before the engine hears about the window. `BrowserEngine.closeWindow` serves Shift-Command-W, the menu, Command-W in an empty window and the close button:

- The page in front, or all pages of a Split View, end first and alone, each as if its tab were closed. When nobody there wants to stay, all others follow together.
- The session keeps the tabs, so the closed window can be opened again with all of them and with the same page in front.
- A page that asks comes to the front with its question. One Stay keeps the window, refuses the other open questions and keeps their pages.
- The engine shows at most eight questions at a time and answers Stay to the ninth without a word. The pages that are left are told again once the open questions are answered.
- A page that hangs or crashes does not hold the window. Chromium 157 ends a hanging page itself after half a second, except a page with a `beforeunload` handler while developer tools are attached to it. After three seconds without an answer Shaar asks any remaining pages. Once every page has been asked, two consecutive quiet intervals bring up a warning. Closing requires an explicit click. Escape cancels and Return cannot discard changes. A late question from a page replaces the warning, and an answer to the old warning has no effect. The hidden popup probe and the visible `close_window_question` case exercise a four-second handler with developer tools attached.
- A quit does not go this way. The engine asks every page itself, see above.

## Which pages can ask

Every page, also a local file, a page of an extension, `blob:`, `data:` and `about:` pages and very long addresses. Where there is no site name, the sheet says "This page may have unsaved changes." Alert, confirm and prompt come from websites only.

## Moving a tab, and changing its Space

A tab that moves to another window loads its page again there, so the page here ends and can ask first.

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

Related: [[Quit_Exit_Verification]], [[Engine_ABI_Conventions]], [[Engine_Layer]].
