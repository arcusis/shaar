# Real window tests

The other engine and app checks run a verification bundle with hidden windows, and some simulate what macOS reports. These tests run the **shipping app** in a visible window on a GitHub-hosted macOS runner, with real mouse and keyboard events (#3974).

## How a run works

`.github/workflows/real-window.yml` selects builds and splits the scenarios into macOS shards per build so every job finishes well within its 90-minute limit and side effects stay isolated:

- `core`: `fullscreen`, `fullscreen_trace`, `launch`, `windows`, `public_sites`
- `prompts`: `dialogs`, `payments`, `notifications`, `permissions`, `screen_sharing` (`notifications` runs before `permissions`; `screen_sharing` runs last because it restarts `tccd`)
- `notifications_refused`: one scenario, because macOS asks about an app only once, and here the answer is no
- `state`: `session`, `profiles`, `private_windows`, `extensions`, `clear_history`, `clear_site_data`, `long_history`, `history_import`
- `history_page`: one scenario, because it fills a history of three years
- `updates`: `update`, `update_window`, `upgrade_retention` (isolated because update cases swap the app bundle)
- `large_upgrade`: one scenario, because it starts the app about eighteen times with 1,000 tabs and swaps the app bundle
- `files`: `upload`, `finder_drops`, `downloads`, `pdf_viewer`, `printing`, `save_and_open`, `certificate_and_media`, `sidebar_order` (`pdf_viewer` runs before `printing` so the one-time local-network prompt is checked there first)
- `opening`: `finder_open_with`, `open_from_other_apps` (the second one makes Shaar the default browser, so it runs last)
- `windows`: `file_tab_relaunch`, `signin_popups`, `multiple_windows`, `links_and_mini_windows`, `move_between_windows`
- `close_window_question`: `close_window_question`, `close_window_time` (the first starts each of its 22 cases with a new profile, the second opens windows with 100 and with 300 pages)
- `tabs`: `launch_shortcuts`, `tab_order`, `hidden_pages`, `long_sidebar`, `sidebar_drops`, `tab_names`
- `spaces_overview`: one scenario, which starts the app with saved sessions and drags slowly
- `panels`: `command_panel_clicks`, `panel_typing`, `panel_return`, `site_controls_low_screen`
- `keyboard`: `popup_keyboard`, `location_answers`, `page_keyboard`, `early_keys`
- `temporary_pages`: one scenario, because it waits until other tabs go to sleep
- `setup`: `setup_clicks`, `install_notice`, `start_inherited`, `ai_agents`
- `calls`: `call_with_sharing`
- `private_commands`: `private_settings`, `private_output`, `private_sidebar`, `private_site_data`
- `engine`: `page_menu`, `page_source`, `bluetooth_question`, `passkey_window`, `new_window_links`, `local_program`
- `page_requests`: `tab_comes_forward`, `certificate_choice` (the second one makes a certificate and a keychain for the run and deletes the keychain afterwards)
- `muted_tabs`: one scenario, because it waits until a tab goes to sleep
- `agents`: `agent_pages`, `agent_tabs`, `agent_start`, `agent_organize`, `agent_page_tools` (the last one takes about 15 minutes, because it waits until a recording ends; `agent_tabs` waits up to nine minutes for a tab to sleep)
- `floating_video`: `pip_return_cases`, `floating_video_cases`
- `departures`, `fullscreen_rounds`, `own_fullscreen_window`, `space_that_closes`, `video_space_order`: one scenario each, because their rounds take most of the time limit. `space_that_closes` may take 120 minutes instead of 90: on some Macs macOS puts Finder in front after every return, the video of 0.3.4 then never closes, and each round takes 38 seconds instead of eight
- `loop_restart`: `jumping_clip`, `loop_restart`
- `intermittent`: `intermittent_rounds` (20 rounds of quitting after a cancelled print, #4017, and 20 rounds of typing an address after a dialog, #4026)
- `popup_blank_repeats`: one scenario with 100 popups
- `panel_click_rounds`, `drag_rounds`, `early_keys_rounds`: measurements that run only when they are named
- `window_endings`, `window_reopening`: closing windows and quitting many times, before a release and only when they are named
- `website_pictures`: takes the pictures for the website, only when it is named
- `pane_sizes`: one scenario, because it changes the pane about a hundred times
- `webkit_change`: `webkit_failed_pages`, `webkit_engine_change`
- `webkit_pages`: one scenario, because each of its cases starts with a new profile
- `webkit_video`: `webkit_protected_video`, `webkit_public_sites`, `webkit_public_music`. They run only when they are named, because they need public servers that others run
- `many_tabs`: one scenario, because it waits until a tab goes to sleep
- `profile_start`: a measurement that runs only when it is named

Each shard installs the app into `/Applications`, then `scripts/real_window/run.py` runs its scenarios. Each scenario starts with a reset loopback server, a deleted profile and the first-run window. After the macOS jobs finish, an Ubuntu `verify` job (`scripts/real_window/verify_shards.py`) downloads all shard artifacts and checks merged completeness across every build.

- `baseline` is the last release, from its published disk image. `Tests/RealWindowTests/builds.json` names it, and this is the only place that changes after a release ("The baseline after a release").
- `candidate` is the shipping bundle of a "Source checks" run (`ci-shipping-*` artifact, kept for seven days). `Tests/RealWindowTests/builds.json` names the run; `null` means the newest successful production run. The `select` job chooses the run once, so all jobs test the same app. It has an ad-hoc signature, so signing, notarization and Gatekeeper are not covered.

The workflow runs for a pull request that changes its own files, and by hand. A pull request that changes only scenario files runs only those scenarios; a change to shared code runs all. The unit tests of the scenarios (`Tests/RealWindowTests/test_*.py`) do not count: no window test uses them, and Source checks runs them. What others merged into production in the meantime does not count. A manual run chooses the scenarios, the build, the candidate run and the runner (`macos-26` by default, or `xcode-27`):

```sh
gh workflow run real-window.yml -f scenarios=fullscreen,windows -f build=candidate -f candidate_run=<run id> -f runner=macos-26
```

The candidate can have another engine than the branch pins, for example in a pull request that changes `pin.json`: production has no build with the new engine yet. Such a run says nothing about the new engine. `verify` compares the two, says so at the top of the run and fails. Start the workflow by hand on that branch, with the Source checks run of the branch as `candidate_run`. When you choose a candidate with another engine on purpose, the run only warns.

`CI required` does not wait for it. A release needs a run with `-f release=true`; see "Release gate".

Some scenarios test what a newer engine brings. `NEEDS_ENGINE` in `select_runs.py` names that engine. A run of all scenarios leaves them out, and says so in a notice, until `ThirdParty/ChromiumEngine/pin.json` pins it. From then on they run without another change. A scenario that you name, or that a pull request changes alone, always runs, and a release run leaves out none. Before you pin the engine, run them against the last release and add what it fails to `builds.json`.

`ONLY_BY_NAME` in `select_runs.py` names the scenarios that only measure, and those that need public servers of others. No run of all scenarios has them, also no release run.

A full run of both builds has 86 macOS jobs and needs about twelve hours of runner time. When all jobs start at once, it ends after about 45 minutes, with the candidate's `fullscreen_rounds`.

The scripts take over the screen and delete the app's profile, so they refuse to run outside GitHub Actions. A single case called from a Python shell refuses too: files outside a run's own folder, such as those in Downloads, are deleted only through `desktop.remove`, and a unit test finds every other call that deletes.

After its last scenario each job looks at the crash reports of macOS, about the app, its command line tool and all helpers. Every scenario has a check for that, "no program of the app crashes", and a report counts for the scenario that ran at the time of the crash (`crash_reports.py`). Only the reason and the stacks go into the evidence, as `crash-<name>.json`. Beside it, `log-<name>.json` has the last lines of the log of the app, its helpers and the kernel from the two minutes before the crash, without paths and addresses, and the memory of the Mac after the job. In a released build a crash is noted and does not count. An update test runs two versions, and until 0.3.4 the helpers had another name. So the job looks for the helpers of both, and the UUID in the report tells whether the crashed program is one of the build under test. If not, the crash is noted too. A report that does not tell counts. The step that withholds memory dumps deletes raw reports.

A job that is stopped, by its time limit or by hand, has a failed check "every scenario runs to its end" that names the scenario it was in. It does not wait for crash reports, because GitHub ends the job ten seconds after its first request to stop. Without this check the results before the stop looked complete.

## What is real

- `desktop.swift` posts `CGEvent`s at the HID level, so they take the same path as a mouse and keyboard.
- Results come from outside the app: screenshots and their pixels, the window list (`CGWindowList`), the accessibility tree, and what the test page reports to a loopback server. The shipping app has no test hook.
- Positions in a page are found by moving the mouse over it and comparing the screen position with the one the page reports. The window position that the browser tells the page is not trusted.
- `appkit_trace.py` reads the AppKit notifications and the window state that the app receives, with `dtrace`. This works because the runners have System Integrity Protection switched off. It slows the app, so no check runs while it is on.

When a website makes macOS ask for a permission, `desktop.dismiss_system_prompt()` answers Don't Allow. An open prompt takes the keyboard, and every later step would fail.

On some cold starts the first click on Skip Setup does nothing. The helper repeats it once and keeps the app's thread stacks in `ignored-clicks.json`. `session/first-clicks.json` holds what macOS counted before and after each of these clicks. If macOS did not count both the press and the release, the hosted Mac lost the click, and it says nothing about Shaar. If it did and the window stayed open, "first-run setup closes on the first click that reaches the Mac" fails. Every scenario has this check. Half of the jobs click the empty desktop before Shaar starts (`clicks_desktop_first`), so that the click on Skip Setup is not the first one of the job. An app that does not quit fails its scenario and is then stopped, so the next scenario still runs.

Command-W closes whatever has the keyboard. `browser.close_window(id)` first brings exactly that window forward, checks the window order and the keyboard, and presses nothing when either is wrong. Do not click a popup's title bar to focus it: most of it is the address field, which opens the address panel, and the app ignores Command-W while that panel is open.

`popup_blank_repeats` starts each round with only the opener open, in front and visible. If it is not, the app starts again with a new profile and `popup-blank-summary.json` records why. A round that could not run is "not run": it fails the check that all rounds ran and is never counted as passed or blank. A popup page can lose its content and still show its background colour, so the check looks for a band that only the content draws.

Reading the accessibility tree switches on Chromium's accessibility mode, as a screen reader does.

## Add a scenario

1. Add `scripts/real_window/scenarios/<name>.py` with `def run(browser: Browser, evidence: Evidence) -> None`. Register the scenario in `SHARDS` in `scripts/real_window/select_runs.py` (otherwise it falls into an `extra` shard) and update the shard test in `Tests/RealWindowTests/test_real_window.py`.
2. Put test pages in `Tests/RealWindowTests/pages/` and include `/report.js`, which reports clicks, keys, focus, size and fullscreen.
3. Use `browser.open`, `browser.click_page` and `browser.click_control` to act, and `check` of a `steps.Case` to record a result. Take a screenshot before, during and after.
4. Add a control: the same steps in a case where the bug cannot happen. It shows that the check can pass.
5. Use `not_tested` when the runner or a public site stops the test. It is never counted as a pass.
6. A released app looks for updates and opens a window when there is a newer version, which takes the keyboard from the page. So every new profile gets Sparkle's setting `SUEnableAutomaticChecks` = NO, also where a scenario starts an older version first. A scenario that needs the check goes into `LOOK_FOR_UPDATES` in `scripts/real_window/run.py`. Builds of a branch have no update feed and never look.

## Many tabs and the start with many profiles

`many_tabs` starts from a saved session of 10 profiles, 30 Spaces and 3,000 tabs, or of a few tabs that were never opened. What the test pages report tells which of them load. For the kill, 20 kept-alive pages (`busy.html`) change their title twice a second, load themselves again after a few seconds and carry the time in their title, so the saved file says how old it is. A worker keeps their time, because the timers of hidden pages wait for each other. Each page has its own moment in the half second and its own number of changes: pages that all loaded once a second kept in step and left pauses of 1.5 to 1.9 seconds, in which the app could save. When there was a pause anyway, the check is not tested.

`many_tabs` also measures how long a person waits for a new page and for the page of another Space, with 1,000 tabs in 2 Spaces, 1,000 in 20 and 3,000 in 30. The times come from the pages, and `speed.py` takes a sample of the app (`slow-*.txt`) once a wait is longer than five seconds. Reading the elements of the app can slow it down. So the first process of each size is measured with its elements unread, and a second one after they were read. `waits.json` has all times, also those of the reading. A long time fails nothing there, only a missing one does. The case with 3,000 tabs does fail when a page needs more than five seconds.

`profile_start` compares starts with 10 profiles and with one, with the same 3,000 tabs: the time until the window is there, until the page has loaded and until Command-L opens the address field after that, and the memory of all processes of the app after 10, 30 and 60 seconds. Memory is the physical footprint, as in Activity Monitor. The profiles have no extensions, so real ones cost more. Run both with `-f scenarios=many_tabs,profile_start`.

## Which bugs the scenarios cover

Each file starts with what 0.3.4 does in the same steps; it was the last release when most of them were written. The expected results come from the bug reports. Add them to `known_failures` only after a baseline run has shown them.

| Scenario | Issues | Expected in 0.3.4 |
| --- | --- | --- |
| `finder_open_with`, `open_from_other_apps` | #4030, #3993, #4060, #4035 | An alert says that Shaar cannot open the file. Open With does not list Shaar for a PDF. Settings shows an error although Shaar became the default browser. |
| `file_tab_relaunch` | #4030, #3993 | Tabs with local files cannot be opened, so they cannot return after a relaunch. |
| `signin_popups` | #3949, #4063 | The sign-in window is as large as a browser window, and the first typing does not reach it. |
| `multiple_windows` | #3994 | Nothing fails in 0.3.4. It guards the tabs, shortcuts and return of two windows. |
| `close_window_question` | none yet | Not measured yet. A window with a page that asks whether to leave is closed with Shift-Command-W, its red button, and Command-W on its last tab, and a Mini window with its red button. After Stay the window must work and the page must have its text. After Leave the window and its pages must be gone. A window with a page that hangs must close, also with the developer tools open. A window without typed text is the control. |
| `close_window_time` | #4242, #4252 | The time from Shift-Command-W until a window without a question is off the screen, five times with one open page, once with 100 and once with 300. It sets no limit; compare `times.json` of two builds. With one page 0.3.4 took between 198 and 384 ms, with 100 pages 1,323 ms. The app opens the pages behind with Command-clicks, and the count is that of the pages that report to the test site, because the sidebar shows only some of the rows. `first page` and `last page` say when the pages ended. The app ends itself when a quit makes no progress for 3.5 seconds. So with 1, 100 and 300 pages, the last one with typed text in the other Space, Command-Q must bring its question before that, with that page in front. After Cancel the app, every page and the text must be there, with the page that asked still in front. The other pages listen for `beforeunload` too, because Chromium asks only pages that do. They are asked first: they belong to the profile that the window used first, and only within a profile is the order chance. With 300 pages each of them thinks for 30 ms, so the question is late on a fast Mac too. When it comes after half of the pages or fewer were told, the case stops, because it proved nothing. `quit.json` has the seconds. In 0.3.4 the question stands over the page that was in front, and with 300 pages the app ended after 8.1 seconds without a question, so its checks after Cancel never run there. |
| `links_and_mini_windows` | #4031, #4032 | A link that starts Shaar opens behind the browser window. The page of a closed Mini window keeps running. |
| `long_sidebar` | #4143 | A trackpad gesture whose first point goes slightly to the side does not move the list at all. A gesture right after a Space swipe ends at the start of the list. A swipe to the next Space and back brings the selected tab into view again, so the list loses its place. With 200 tabs the selected one stands in the faded lower edge after the launch. With Reduce Motion, closing a tab moves the list to another place. The wheel does reach the last tab; the wrong height of the list was only measured offscreen. |
| `spaces_overview` | none | Nothing in the overview can be dragged and its rows have no menu, so every check of a move fails. |
| `sidebar_drops` | #4237 | Tidy moves the list by 94 points, so the first two pinned tabs are no longer in view. Their order stays. The name field of a new folder, a drop on the button of a far Space and a drop after a swipe work. After a drop on a row the list stood 241 points lower in the one run that shows it. In 0.3.5 the list moves down by about a row when a drag begins in a profile without favorites, so a tab that is let go where it was taken makes a split with the row above it. The list should stay in place now ([[Profile_Favorites]]), and a check says so. The test still looks for the row while it holds the tab. A tab held over a pinned one shows "Create folder", but letting it go makes a split: the app forgot the hold before the drop arrived. It guards drops on rows, on the button of a far Space and after a swipe changed the Space while a tab was held, the name field of a new folder, and Tidy and Clear in a list that was built again. The shortcut for the next Space does nothing during a drag, and a tab let go on New tab does not move. Before it looks at rows under the pointer, another app comes to the front once: typing hides the pointer, and the movements of a test do not bring it back. |
| `tab_names` | #4348 | A pinned tab gets a name from **Rename Tab…** in its menu. Escape leaves the title, Return keeps the name, and the name must still be there when another page has loaded and after a restart. An empty name brings back the title. The menu of 0.3.5 has no such entry, so the case ends there. |
| `private_sidebar` | #4315 | A private window with three tabs stands beside an ordinary one. It must show no Pinned section and no Favorites, and its tab menu and the shortcut must offer none. A new folder stands among the tabs, and a tab held over another makes a folder of both. The menu of the Space renames, moves and deletes one. Clear says what it closes. In the ordinary window a tab can still be pinned. 0.3.5 shows both parts, and the shortcut moves the third tab to the Favorites. The next step has to drag that tab, so the case ends there. |
| `save_and_open` | #4346 | Its case "bookmarks file in and out" is not tested, because 0.3.5 cannot export bookmarks. Later builds must export every folder, name, address and date that was imported, from the Bookmarks window and, in a second profile, from the menu. The file comes in through the import gate. |
| `launch_shortcuts` | #4083 | Shortcuts pressed during the launch animation do nothing. Opening its tabs can lose a typed address (#4026). |
| `tab_order` | #4086 | Control-Tab follows the sidebar after some launches and the last used tab after others. It can also change while the app is open. |
| `command_panel_clicks` | #4097, #4114 | The first click only closes the command panel. A press in the other Split View pane gives no click, and typing, selecting, dragging and fullscreen (#4127) do not work there. A right-click does. |
| `panel_typing` | #4101 | After a return to a window with an open field, typing goes nowhere. |
| `panel_return` | #4097 | A click beside the open panel only closes it. After a return by a click, typing goes to the panel. Not known yet in 0.3.4: Escape right after the return, and moving the window by the space beside the address. |
| `site_controls_low_screen` | #4182 | The panel is as low as the screen and does not scroll. The name of the site is cut off at the top, Developer Tools and Inspect Element at the bottom, also with the button near the lower edge and in Hebrew (run 51233269123). Reload is the control. With engine 72 the panel has two more rows and Reload lies at 723 instead of 637, below the edge of the runner's screen, so the test turns the wheel to it (run 51442635357). Three cases press Escape with the keyboard in the page, Escape after a click in the panel, and Command-R. The panel has to close, and the page must not get that Escape but the next one (#4211). In 0.3.4 the panel stays open in all three, and the page gets the first Escape too. |
| `popup_keyboard` | #4063 | A popup that the user opened gets no typing until it is clicked. |
| `location_answers` | #4025 | After Don't Allow in the macOS question about location, the keyboard is lost. |
| `page_keyboard` | #4033, #4034, #3994 | Shift-Command-Delete does nothing while a page has the keyboard, and Paste and Match Style in the Edit menu is off. Its shortcut and Command-F work. The last case (#4279) types into the page, without a click, after the command panel, the find field and the side panel closed, five times each. |
| `early_keys` | #4250, #4278 | Letters typed at once with Command-F or Command-T can go to the page instead of the field. How many depends on the time until the field has the keyboard, so none of these checks fails in every run. In run 51288572022 `heron` became `on` with one tab and with 1,000. In run 51297912675 it became `eron` with 1,000 tabs and lost nothing with one, but there `né` became `é`. With one tab, three and then all five addresses typed at once with Command-T did not open. With 1,000 tabs the case stopped in both runs, because the page did not answer the mouse. The cases in fullscreen type an address at once with Command-T while the page is in fullscreen: in the browser window, from the macOS web engine, and in a window of its own (hidden setting). |
| `temporary_pages` | #4081, #4174 | The tab closes at once. After Shaar refused the tab of a page, the page in front is blank. |
| `move_between_windows` | #4174, #4258 | When a tab moves to another window, the page in front of the window it leaves goes blank, if the moved page has a leave handler. Eight more seconds and a click on its tab do not bring it back. Another tab and back does. A page with unsaved text asks before it moves: after Leave the tab opens in the new window, after Stay it is in the old one with its text. In 0.3.4 nobody sees the question, and Command-Q does nothing afterwards. The same page when its Space is deleted or gets another profile. |
| `setup_clicks` | #4082, #4004 | A click a few points beside a button does nothing. One click on a control in the inactive window works. The green panel ends below the title bar. |
| `install_notice` | #4085 | The open sheet and an ended request say nothing. |
| `private_settings` | #4084 | Settings cannot be opened. |
| `private_output` | #4098 | Print and Save Page As are off. |
| `private_site_data` | #4321 | It needs engine 73. Older apps block what websites save in a private window. The scenario saves one word in an ordinary window and another in a private one, in five ways: cookie, local storage, IndexedDB, cache and service worker. It then searches every file of the data folder for both, after the last private window closed and after the app was ended by force. The ordinary word has to be found, or the search would prove nothing. |
| `page_menu` | #4077 | The menu of a page lists View Page Source, and View Frame Source inside a frame, but neither opens anything. |
| `page_source` | #4077 | 0.3.4 lists the commands, but they open nothing, and 0.3.5 has none of them. Needs engine 73: the source of a page and of a frame opens in a tab in front, with Reload, Find, Copy URL and Print. |
| `bluetooth_question` | #3983 | macOS asks for Bluetooth while a page loads. |
| `notifications_refused` | #4391 | A website that the user allows hears yes at once, although nobody has answered macOS or macOS got a no. |
| `passkey_window` | #296 | 0.3.4 has not been measured. In the app of `production`, a page that asks for a passkey opens a window that names the site, and Cancel or Escape closes it and tells the page no (run 51221090329). No passkey is made or used. The hosted Mac has no Bluetooth, so the QR code for a phone is not tested, and `not_tested.json` names that check. |
| `start_inherited` | #3999 | Every way to start works, also when the program that starts the app leaves a pipe, a file or sockets open in it. |
| `ai_agents` | #4236 | The app has no tool `shaar` and no page "AI Agents", so only the first check runs, and it fails. The scenario needs a build with `SHAAR_BUNDLE_TOOL=true`. Claude Code and Codex are stand-ins from `Tests/RealWindowTests/stand_ins` with a home folder of their own. The scenario starts the command that Connect wrote into the settings of each, and lists tabs, opens one and reads its page over MCP. |
| `arc_import` | #4339 | The Library asks for a file instead of opening the gate, so every case stops at its first step. The scenario puts an invented Arc sidebar at the usual place and stops at once if the Mac has an Arc folder. `measures.json` keeps the pictures per second of the walk and the memory before, with and after the gate. "Keys at the gate" (#4421) presses real keys while a field of the page under the gate has the cursor. |
| `chrome_import` | #4368 | As `arc_import`, with two invented profiles of Chrome. "A folder chosen at the gate" (#4425) puts them at another place and chooses that in the file panel. It stops at once if the Mac has data of Chrome. |
| `firefox_and_edge_import` | #4368 | As `chrome_import`, for Firefox and Edge. One case has 20,000 visits; `long-history.json` keeps how many arrived every five seconds, counted in a copy of the file of the engine. With 100,000 visits on a hosted Mac, 10,000 arrived in the first 30 seconds, 54,000 in 5 minutes and 96,000 in 17. |
| `clear_history` | #4121 | Settings says that the history could not be cleared, and the Library still lists every page. The local file of the second case does not open (#4030). |
| `clear_site_data` | #4122 | Without an open page, Settings says that the cache and the site data could not be cleared. What a new tab finds afterwards has not been measured yet. |
| `long_history` | none yet | The search in the Library finds only loaded pages, and Load more ends with an error. No file keeps the closed tabs, and Clear History leaves Recently Closed as it was. Read in the code, not run yet. The history page of engine 73 has no such button: there the scenario scrolls through 5,200 pages down to the oldest one. |
| `history_page` | #4309, #4310 | Not run with 0.3.5, which has only the panel. Needs engine 73: Command-Y opens a page with one bar for each day and the pages of every day of three years. It searches, takes a typed day, deletes a page, a website and a day, reopens a closed tab, clears the last hour, keeps one year or three months, and does it in Hebrew. The history file is read after the app has quit. |
| `history_import` | #4276 | The import of a history with 5,002 pages is refused as a whole, and so is every history from two of the six sources. The scenario imports such a folder twice through the Library and the real open panel, then closes the app and counts the pages and visits in the database of the engine. The second import must add nothing. |
| `large_upgrade` | #3974 | Nothing fails in the last release, where the scenario updates it to itself. It guards everything that the old version saved: windows, Spaces, tabs, settings, sign-ins, history, a bookmark, a permission and an extension. `way-back.json` lists what the old version loses when it opens the data of the new build. With the large session nothing reads the elements of the app: pages report to the test server, files say what is saved, and pictures show the rest. `speed.json` has the seconds from Return to the loaded page and from the key for a far Space to its list, for both builds. 0.3.4 can lose the first letters of an address. Then the tab that opened instead is closed and the address is typed once more. When the old version still saves a Space that shows another page than one of the session, the comparison is not tested. |
| `new_window_links` | #4113 | A Shift-click on a link and Open Link in New Window show no window and no tab, but the page loads and keeps running. |
| `tab_comes_forward` | #4173 | Within five seconds of a click the tab comes forward in its own window, also when another Shaar window or another app is in front. The other Shaar window stays in front. The other app does not: Shaar becomes active and its window covers that app. Long after the click nothing changes at all. |
| `certificate_choice` | #3974 | A site asks for a certificate. The choice is a window that never comes on the screen, and the page waits. With nothing to choose the page loads. Once the choice is shown, the test chooses in one case and cancels in the other, and the site notes what it received. The pictures `choice` have to show the whole long name of the site. With that name the link of the warning has two lines, and until 23 December the click went between them, so in the second case no site was ever asked. |
| `profiles` | #4289 | Command-W does nothing in the window for connecting an account. The case opens that window from Settings, closes it with Command-W and with Shift-Command-W, and nobody signs in. The browser window and its tabs have to stay. |
| `muted_tabs` | #4155 | A tab that the user muted must stay silent after another page, Restart Page, a move to another window and sleep. In 0.3.4 it is heard again after each of the four, and the player offers Mute again (run 51381264014). macOS is asked which programs send sound, so nobody has to listen. Pointing at Mute in the player opens the volume below it, and the button moves 20 points up, away from the pointer. The test follows it and keeps both places. |
| `pane_sizes` | none | In Split View the page is as large as its pane after a click in the other pane, after Control-Tab, after the divider moved, and it fills the window when the other pane closes. With engine 71 the page of the selected pane sometimes stays laid out for the whole window. Run 51316643218: with engine 71 the size was wrong after 4 of 40 clicks, 15 of 40 times after Control-Tab and once in 10 after a move of the divider with a click. In 0.3.4 it was right every time. Closing the other pane was measured only once in that run, because the test opened the wrong page again. With that repaired, 0.3.4 passes every check (run 51319516158). In run 51442635357 neither page of 0.3.4 had the keyboard after the fortieth click. The test looked only once, so it is not known how long that lasted; it waits five seconds now, and says so. |
| `call_with_sharing` | #4175 | No call connects, except through a server without UDP. So every case that shares something stops before it (run 51381264014). A page that changes its address during a call, or asks some seconds after the click, is refused. Needs the next engine. The buttons of the picker of macOS are not in the accessibility tree: the test chooses a window by a click on it, and "Share Entire Screen" by its place, after a look at its colour. The log of macOS (`tccd`) shows whether the app asked for access to the screen; a missing question shows nothing, because macOS asks only once. |
| `many_tabs` | #4174, #4249 | When an open tab moves to a second window, the page in front of the first window goes away, also when the second window closes. With 3,000 tabs in 30 Spaces another tab comes after 4 to 10 seconds and the next Space after 9 to 18. After Command-T the address field can still be empty two seconds after the typing; Return then opens no new page, and that time is missing. A kill while pages load without a pause loses about 14 seconds. |
| `local_program` | #4146 | It needs an engine that asks the questions (ABI 1.31). Older builds ask nothing, and the page gets no answer. The entries for 0.3.4 agree with run 51440934275. In Hebrew, macOS puts invisible marks around the phrase inside a question, and around it twice when it also has Latin letters, so texts are compared without U+2066 to U+2069. |
| `departures`, `space_that_closes`, `pip_return_cases`, `floating_video_cases` | #4039 | After some returns the floating video stays open. This is rare. The video floats behind a sheet and when only Finder is active, and does not float for a mini window. |
| `video_space_order` | #4111 | The floating video is never drawn on another app's fullscreen Space. When that Space exists before the video opens, the controls are missing too. |
| `loop_restart` | #4135 | On another Space the floating video is never drawn (#4111). No video opened in 5 of 80 rounds. The candidate with engine 70 failed in 2 of 80. |
| `jumping_clip` | #4135 | No video opens while the clip jumps, in 4 of 4 rounds. With engine 70 it is the same. With a test build of engine 71 the video opened in 4 of 4. |
| `webkit_protected_video` | #4096 | Settings has no "Your sites" section, so every case stops there. With the web engine of macOS, on a real Mac with macOS 27.3: a short FairPlay test stream plays with its licence and not without it. A film plays for three minutes, after a jump, in fullscreen and in a background tab, and the next title plays on behind another tab and behind Split View. Not measured: macOS 26, the notice with "Open in Safari", and the restart of a live stream that stands still. The live stream starts three times, because some starts stand still in a plain WebKit window too; one start has to play, and each one that does not has to offer Safari. A film with several keys cannot be tested with the public stream for it: a plain WebKit page gets both licences and usable keys and still does not play it. A hosted Mac is a virtual machine and did not play the streams, so there the cases end as not tested. The scenario needs no account and says nothing about a streaming service. |
| `popup_blank_repeats` | #4093 | Some pop-ups count as hidden while they are in front, and a few stay white. |
| `hidden_pages` | #4093 | Not measured yet. With engine 71 a page that nobody can see draws nothing, in all seven ways to lose sight of it. |
| `fullscreen_rounds` | #3955 | Website fullscreen ends by itself within five seconds. |
| `own_fullscreen_window` | #4094 | The page fills the browser window, and fullscreen ends by itself (#3955). There is no setting for a window of its own. |
| `webkit_public_sites` | #4096 | Settings has no "Your sites" section, so every case stops there. |
| `webkit_public_music` | #4096 | Settings has no "Your sites" section, so the case stops there. With the web engine of macOS, on a real Mac with macOS 27.3: a public set of free tracks played without an account and went on through four changes of track during 150 seconds in a background tab. The tracks are not protected. |
| `webkit_engine_change`, `webkit_failed_pages`, `webkit_pages` | #4238, #4122 | Settings has no "Your sites" section. One check says so, and the cases that need it do not run. Clear Cache and Clear Site Data report a failure while no page is open, and the engine did not answer later either, in 210 seconds. |
| `agent_pages` | #4245, #4266 | The app has no tool `shaar`, so only the first check runs, and it fails. The case with the pointer looks at the colour on the screen and in the picture that the agent takes. |
| `agent_tabs` | #4245 | The app has no tool `shaar`, so only the first check runs, and it fails. A page that an agent uses reports that it is visible although it is behind, so the scenario looks at the colour on the screen. |
| `agent_organize` | #4265 | The commands are unknown, so the first of them fails. The tabs are saved ones that were never opened, because the point is their number. |
| `agent_start` | #4264 | A command fails while Shaar is closed. Three agents ask at once while a window of another app has the keyboard. The scenario records every app that comes to the front, so a short moment counts too. Then a click in the Dock, and in another start a click in the window, must bring Shaar to the front with the keyboard, while the other app still runs. An unfinished setup must stay away. After a quit by the user, a command of an agent that worked there must not open Shaar. |
| `agent_page_tools` | #4245 | The app has no tool `shaar`, so only the first check runs, and it fails. With AI control and engine 73 a page that runs `debugger` goes on while an agent reads its console. In 0.3.5 it stops for up to 15 seconds ([[Agent_Page_Record]]). |

A floating window in the window list is no proof that the user sees the video. On another app's fullscreen Space the list can hold only Shaar's transparent controls, which have the frame of the video but no title. `Departure.check_drawn` therefore looks for the colour of the test clip in the picture of the screen, near the lower edge of that frame, where it is shaded least, and a little higher, because the Dock can cover the edge. `Departure.check_above_dock` then compares the video's lower edge with the visible screen area.

Every round of a departure keeps `round n-macos.jsonl`, with the Spaces and all windows of the app on every Space, and `round n-order.json`, with the times in milliseconds after the departure: "Space exists", "Space in front", "video shown" and "video joined", which is when the video got the Space in front. "meaning" says in words why a video is or is not there. The Spaces come from functions of macOS that are not public, through `desktop.watch(everywhere=True)`. `space_order.py` reads them.

`round n-page.json` has everything that the page reported from one second before the departure until the return, by the clock of the page. If a video is missing, look at three things there. `seeking`, `seeked` and `waiting` with `readyState` say whether the video had data. "user activation" says whether the browser asked: a request that is refused before it reaches the video leaves the page active for about five seconds. If the page never became active, the browser either did not ask, or Chromium took the request and turned it down before the page could notice. The page looks every 20 ms.

When the active app ends, macOS chooses the next one. In all 691 returns recorded so far it chose Shaar, always before the page was visible again and at least 180 ms before the video closed. So this cannot show whether the closing video would activate Shaar. The Finder case of `pip_return_cases` therefore makes Finder the active app before the other app ends. `round n-return.json` says which app became active at what time. In the first run of these steps, the video of the candidate closed in all three rounds and Finder stayed active. In 0.3.4 the video stayed open in all three (#4039), so there the check counts as not tested.

`loop_restart` leaves while a clip of ten seconds is about to start again, 20 times to another app and 20 times to another Space. It waits for the clip instead of moving its position, because that would be a jump of its own, and it does not press a key, because that would make the page active. "the clip starts again 50 to 400 ms after leaving" counts as not tested when the round missed the moment. It also counts as not tested when the user never left: no video opened, macOS says that Shaar is in front, and it reported no other active app since the way out. That happened once in 660 rounds of `loop_restart` and `jumping_clip` (run 51594595394). A second such round in a case stops it. When Shaar comes back to the front by itself, the round still fails. In the first 80 rounds the clip came 0 to 76 ms sooner than planned, and once 69 ms later, so the plan starts at 130 ms. From "seeking" to "seeked" it took 6 ms in the middle and 45 ms at most. The detail of the check has the times of the new start, the first data, the floating video and the browser's request.

A round without a floating video leaves one of two traces. If "page became active" lies between "clip starts again" and "clip has data again", at most 20 ms later, the engine refused the request because the clip had no data. This was so in 5 of the 7 rounds without a video. If the page never became active, nobody asked. That fits the second way in #4135: the app reads the state of the page every two seconds, and a reading in this moment says that there is no video. The records do not show when it reads, so this is not proven. A round in which the video opens rarely shows when the browser asked. So a run without a failure does not show that a request came in this moment.

`jumping_clip` shows it. When its clip starts again, the page lets it jump every 4 ms for two seconds, and the user leaves for another app as soon as that begins. A jump takes longer than 4 ms, so the clip has no data from before the departure until long after the browser has asked. In the first run there was no moment with data in any of the 12 rounds. "the clip has no data from leaving until the video floats" compares the page's own record of every jump with the time of the floating video, and counts as not tested when there was data in more than 5% of that time. Its detail says whether the request was accepted, refused or not seen. Two controls must pass in every build: the same departure while nothing jumps, and a case in which the user stays. There, jumps alone must open nothing, and the page must be able to open its video itself in the middle of them. So the jumps are not the reason when a video opens or stays closed.

The test server keeps what the pages report until the scenario ends. A new profile does not clear it. If an earlier case used a page with the same name, `site.events()` and `site.wait()` need `since`, or they find the reports of that case.

`spaces_overview` moves tabs, a folder and Spaces between the cards of the overview, with a picture before, during and after each drag. The outline of a card and the line beside it are read from these pictures. For "drag along 30 Spaces" the pointer rests 4 points inside the edge of the strip until a later card is in sight, then it goes back to the middle and drops there. "move after a new start" is the control for "move in Hebrew": both start the app again in a language and drag the same three tabs one after the other. The result of each move has what macOS counted of the button. If it counted the release and the tab did not move, the app is at fault. "move among 3000 tabs" has no limit. The pointer goes to and fro over two cards for ten seconds, first free and then with a tab, while the helper asks the app a small question again and again. The app's main thread answers, so a long answer is a time in which it could draw nothing either. It is not the frame time itself. The first look at the element tree takes more than ten seconds there, so this case waits up to 90 seconds for the sidebar and writes down how long it took. Compare the numbers only with another build in the same run; before the overview had drags, only those of the free pointer mean something.

`hidden_pages` asks the opposite of `popup_blank_repeats`: whether a page stops drawing when nobody can see it. The page counts its own pictures and reports them four times a second. Chromium asks a hidden page for none, so the count stands still for four seconds. One control page counts with a timer, goes on behind another tab and has to be noticed. The window to connect an account shows the provider's own page, which reports nothing, so the scenario counts the colours in its picture. If that page does not load, the check counts as not tested. Display sleep is not covered, because the screen of the hosted Mac has to stay on. In the first run with engine 71 a hidden page drew no picture in four seconds, and a visible one drew between 179 and 225.

`video_space_order` changes the order of these events. The first run compared 0.3.4 with a candidate of 0.3.5:

| The other app | Video shown | 0.3.4 | Candidate |
| --- | --- | --- | --- |
| goes fullscreen after 0 to 500 ms, also with Stage Manager | 304 to 1328 ms before its Space is in front | never drawn there (60 rounds) | always drawn there (60 rounds) |
| is already fullscreen | from 68 ms before to 103 ms after its Space is in front | never drawn there (10 rounds) | never drawn there (10 rounds) |

In 27 of the 60 rounds the Space already existed when the candidate showed the video, so it is not enough to know that the Space exists. What counts seems to be whether it is already in front. No round had a video that was shown between the two rows. "the order of Space and video is recorded" only says that the times are known; the other checks judge the video. When macOS gives no times, that check counts as not tested.

`own_fullscreen_window` tests the hidden setting `separateFullscreenWindow` in regular and Mini windows. `browser.hidden_settings` writes such a setting into every new profile of the scenario. The scenario has two groups. "setting off" is the control: it must do what the app does without the setting. "own window" has the setting on, and first looks whether the page really has another window, because the app silently keeps the old way when its engine is too old. A build that does not contain the name of the setting counts as not tested.

Both groups use the checks of `fullscreen` and `departures`. On top of them they check, on every way out, that the page keeps its document, gets the keys, and that no video floats even for a moment. With the setting on they also check that the browser window keeps its size behind the page, that the page is never told that it is hidden, and that its window is gone afterwards. These things differ on purpose from the way without the setting:

- Command-W and Shift-Command-W end the fullscreen and keep the tab. The control shows that Command-W closes the tab otherwise.
- A swipe to the browser window brings the page back there. Without the setting the video floats, which `departures` covers ("fullscreen to the desktop Space").
- A page whose video cannot float stays fullscreen after that swipe, and the browser window shows a button to end it.

Two cases do the same with and without the setting. In "Split View" the page has to return to its own pane, and the page in the other pane must not load again. With the setting on, that page must not even change its size, because the browser window keeps its layout. In "page that floats its video" the page calls `requestPictureInPicture` itself after a key. The engine then ends the fullscreen, and one video has to stay above the browser window until the page closes it. When the browser refuses the request, the case counts as not tested.

The browser window keeps its size behind the page, so its frame does not tell when the return is over. `leave` therefore waits until the page's window is gone and two seconds more, and looks for a floating video all that time. The app keeps the window of the last floating video, which fades out off the screen; such an old window counts only when it is on the screen. In the first run the watch ended too early, so a video that opened after Escape was missed.

Chromium keeps the keys from the page while one of the video's own controls has the focus, which a click on it does. In "native controls" the page therefore hears no key after "the site's button". The key counts as arrived when the page says that the user is active more than five seconds after the click. "focus" in the reports is the element that has the focus; for these controls it is the video. The control with the setting off does the same.

Four things in this scenario depend on what macOS does:

- The title bar over a fullscreen window is a window of its own (as wide as the screen, 32 points high) and has no accessible controls. The green button is clicked at its place in that window. The pointer then goes away: the green button of the browser window is at the same place, and there macOS opens its window menu ("Move & Resize"), which takes the keys.
- macOS can ignore another app's request for fullscreen while it still leaves the page's Space. The other app then asks again, up to four times. If it still has no Space, the case stops with that reason and does not blame the floating video.
- A floating video shows its controls, which darken it, under the pointer and while it has the keyboard. The pointer is moved away before the picture. In the first runs the video was dark in all nine rounds of "swipe to an open app" and in no other departure, and only there macOS named the video as the window with the keyboard. So "the floating video does not take the keyboard" is a check of its own.
- In "Split View" each page first has to notice the mouse over its pane. The check keeps what both pages say about `hidden` and `focused`.

`<way>-page.json` has everything that the page said from the request for fullscreen until after the return.

Not covered are two displays, a page with docked developer tools, and a swipe on a real trackpad.

`playback.py` measures sound and picture from the reports of the page, four times a second: by how much the video fell behind the clock within three seconds (at most 0.5 s), and how long nothing new was decoded (at most 1 s each for sound and picture). The measurement covers at least these three seconds. For "the button in the browser window" it starts when the page is visible again, because the page was out of sight before. These limits are estimates; compare them with the values of the control in the first run. The runner has no speakers, so nobody hears whether the sound arrives.

In "two quick swipes" the second swipe has to come before the first is over. In the first runs nothing came of it, and the time at which it was sent was not recorded. The case now sends both in one go and tries three pauses. It counts only when the browser window was in sight and the page is still fullscreen. When the page is back in the browser window each time, which is right too, "the page stays fullscreen" counts as not tested, with the Spaces that macOS reported. macOS has no public way to fake a trackpad, so a swipe is the keyboard shortcut for the next Space. The browser allows a second request for fullscreen only shortly after a click or a key, and one click allows one request. If the app ends the fullscreen again, the page asks once more and the browser refuses that with "Permissions check failed". So these cases count as not tested only when no request got through.

The `webkit_*` scenarios need a local page that belongs in the macOS web engine. The app has no test hook and no local entry in its list for that. The test server answers under two names, which are two sites for the browser: `page_engine.py` adds `127.0.0.1` by hand under Your sites in Settings, and `localhost` stays in Chromium as the control. It also switches off "Always use secure connections", because the server has no certificate. `report.js` names the engine in every report. The built-in list needs real addresses, so `webkit_public_sites` opens each public page once, plays nothing and reads the engine from the notice. `webkit_failed_pages` types https addresses that cannot be loaded. While secure connections are required, a good page needs a certificate that macOS trusts, so that case opens `example.com` and `example.org`, each once. Playback on a streaming service, sign-in, folders, Favorites, moving a tab to another window and a second profile are not covered.

Command-Backtick changes windows in `panel_typing`. `panel_return` comes back with a click instead.

Hosted Macs have Reduce Motion on, and the launch animation then ends after 2 seconds instead of 8.6. A lost key looks right after so short a wait. `reduce_motion.py` therefore switches the setting off for `launch_shortcuts`, checks that macOS reports it, and puts the old value back. It refuses to run outside GitHub Actions. One case keeps the setting on.

A fix can make a button larger than what is drawn. `setup_clicks` therefore measures its near misses from the text or circle in a picture of the screen, because the accessibility frame grows with the button. Each check records the frame, what is drawn, and the click.

The buttons and the text field of setup accept the click that activates their window by themselves, in 0.3.4 too. No case can therefore show that macOS swallows it. The cases in the inactive window guard this.

A click on a floating video lands on Shaar's own controls above it, which leave the keyboard with the browser window. A floating document does take the keyboard. `tab_order` presses Control-Tab after a click on each. In 0.3.4 no floating document appears (#3947), so that case fails there.

macOS asks for Bluetooth once per app, and `payments` refuses that question. `no macOS prompt on page load` in `permissions` runs later and opens no page that asks, so it cannot show #3983. `bluetooth_question` therefore makes macOS forget the answer before each case, on GitHub Actions only.

In `command_panel_clicks`, the case with two panes makes the same clicks without the panel first. If the first click is lost there too, the panel is not the cause.

Three cases of the same file look at the second after a drop in the other pane. Shaar selects that pane by itself a moment after the drop: the sidebar showed it after 0.36 to 0.42 seconds in 12 rounds. A shortcut in between could act on the page the user just left (#4114). A build without that repair failed all 12 rounds with a shortcut, and the build with it passed them all. `desktop.drag_then_key()` presses Command-W or Command-L 0.1 seconds after the drop, and each round records the time. Not every drag starts (one of 18 did not in run 51088937024). Such a drag is repeated up to twice, and each round records how many were lost. A drag that started is never repeated. A round is `not tested` when the key came later than 0.2 seconds or when none of three drags started, as in 0.3.4. `desktop.drag_and_watch()` presses nothing and notes every 50 ms which pane is selected. The samples are in `*-samples.json`.

A hosted Mac sometimes loses a click of the test tool, or only its release, and then believes that the button is held. `desktop.click()` therefore reads how often macOS counted the press and the release, from the moment the pointer is in place until both are there, at most one second:

- Neither was counted: it makes the click once more.
- Only the release is missing: it lets go once more. A second press would be a click that nobody made.
- Both were counted: nothing is repeated, so a click that the app ignores stays a failure.

If macOS does not count the repeated part either, the round or the case is "not tested" (`ClickNotCounted`). `results.md` says how many clicks were lost at first and which part, and calls more than two in one job too many. `results.json` has the counts of each, and when the tool posted the press and the release. In `fullscreen_rounds` such a stop still counts as a failed round. The first click on Skip Setup, a right-click, a click with Shift or with a shortcut, a prepared click, `drag_then_key()` and `drag_and_watch()` are not repeated.

Now and then a drag inside a page does not start. In five runs with the new app this came six times in about 110 drags: twice in the pane that was in use, where macOS had counted the press and the release, and four times in the other pane. There the next try got lost too, each time, and in all three cases with Command-L right after it that shortcut did nothing either. Run 51306250679 showed the cause, and it is a fault of the app: after a change of the pane the page of that pane sometimes stays laid out for the whole window, 1024 points wide in a pane of 398, until the next change. The picture still looks right. The page then tells the test a wrong place for its card, and the press goes past the window, there to the Dock. `pane_sizes` asks for the size directly. While a drag is held, the tool therefore asks macOS every 5 ms whether the button is down (`button` in the result, one entry for each change). For a drag that did not start, `command_panel_clicks` keeps that and every report of both pages in `*-lost-drag.json`, with a picture. `drag_rounds` makes 40 drags each in one page, in the pane in use and in the other pane, and keeps the same. The check of the pane in use does not repeat a lost drag, because it could be a fault of the app.

`desktop.drag()` and `desktop.drag_on()` count the same way. If only the release is missing, they let go once more where the pointer is. Without that, the dragged thing stays on the pointer until the next release, and drops there. In run 51225091334 this happened to the first drag in Hebrew of `spaces_overview`: the tab went to its card with the release of the next drag. That run had no counts for drags yet.

`desktop.type()` counts letters the same way and ends only when macOS has all of them, at most one second after the last. Twice an address in the Command-L field lacked exactly its last two letters (runs 51240361913 and 51261396145). The tool used to end 50 ms after the last letter, and letters that macOS has not taken by then can get lost. When the address is not complete after two seconds, `type_address()` looks for ten more:

- The rest came late: the case goes on, and `results.md` and `typing` in `results.json` say so.
- The rest never came: the case fails, and says how many letters macOS counted. If it counted all of them, the app lost them. If not, the test tool did.

A count that was complete only after 50 ms is noted too, because the tool would have ended before it. No letter is typed twice, except in `large_upgrade`: there an address that 0.3.4 lost is typed once more, after the longer look.

A click in `command_panel_clicks` that failed is not repeated by the scenario. The test waits five more seconds and says in the result what happened: whether the panel closed, which parts of the click the page counted, and what arrived late. Every report of a page carries the counts, so a click is known even when its own report gets lost. `rounds.json` has every round, with `blur` and `focus` when the page lost the keyboard for a moment and got it back.

`panel_click_rounds` makes the same clicks in ten new profiles, 500 with the panel and 500 without it. If clicks get lost without the panel too, the panel is not the cause. Runs with the same inputs share a queue on GitHub, so a second one waits for the first, and a third takes the place of the second. For runs side by side, add commas after the name: `panel_click_rounds,` and `panel_click_rounds,,` select the same.

`private_output` answers the questions of macOS before each key, and closes a panel that a case left open.

`steps.py` holds `Case`, which names the checks and pictures of one case, and `run_cases`, which runs them one after the other so that a case that stops does not hide the next. `tabs.py` holds the steps that need to know which tab is on screen. `site_controls.py` opens the panel of the site controls and clicks an entry in it. On a low screen the panel scrolls, so it first brings the entry into view, and it never clicks where the panel ends and the Dock begins. `desktop.hold_control()` presses several keys while Control stays down.

## Known failures

`known_failures` in `builds.json` maps a check (`<case> / <check>`) to the issue that describes it. A listed check must fail: if it passes, degrades to `not tested`, or is never checked on a full run, the run fails. On sharded full runs, the `verify` job enforces this completeness across the merged shard results for each build. This keeps proof that a check can see its bug. Remove the entry when a build with the fix becomes the baseline.

A pull request that adds a check says what the last release does with it, because a failure without an entry turns the baseline of every later full run red. Before the merge, run its scenarios on both builds and enter each line that the baseline fails, with its issue. Enter only lines that a run has shown. If you cancel the automatic run to save time, start the scenarios by hand:

```sh
gh workflow run real-window.yml --ref <branch> -f scenarios=<scenarios> -f build=both
```

A run with `build=candidate` is not enough: #4294 and #4317 had only that, and 0.3.5 fails nine of their new checks (run 51625445471). No unit test looks for this, because many names of checks and cases are put together while the scenario runs.

`only_with_scenario` holds the known failures of a scenario that a full run can leave out, such as `muted_tabs` while its engine is not pinned. They count only in a run that has the scenario.

A run where every check is `not tested` (zero passes and zero failures) also fails.

A bug that does not happen every time goes in `intermittent_failures`, where a pass is accepted too. `round n` in a name stands for any round, in `known_failures` for every round.

The candidate is allowed to fail two things only:

- A known limit that has its own issue and does not hold up a release goes in its `known_failures`. The run turns red when it starts to pass. There is none now.
- `before_engine` holds what a newer engine repairs, under the number of that engine. It counts only while the tested app has an older one. The app says which one it has in `Contents/Resources/ChromiumEngine/pin.json`. With the new engine, when the app does not say, or in a release run, the same failures are red. Remove the block once that engine is pinned.

Every other bug keeps the run of the candidate red until it is gone.

How often 0.3.4 failed in the first full run of the suite, or in the run that is named, to compare a later build with:

| Issue | What happened | Rounds |
| --- | --- | --- |
| #4039 | The floating video stayed open after a return from another Space (`space_that_closes`) | 9 of 160 |
| #4039 | The same with Stage Manager on (`floating_video_cases`) | 1 of 37 |
| #4039 | The same when another app goes fullscreen after 300 ms (`video_space_order`, run 51088937024) | 1 of 10 |
| #4093 | A pop-up counted as hidden while it was in front (`popup_blank_repeats`) | 21 of 100 |
| #4093 | A pop-up stayed white (`popup_blank_repeats`) | 2 of 100 |

## Release gate

`release.sh --upload` needs `--real-window-run <run id>`. `scripts/real_window/release_gate.py` reads the run in two steps:

- `check`, before the build. The run is a successful manual run on `production`, started with `release`, for the commit being released. The candidate's package is the one that Source checks built from that commit after the push to `production` (same SHA-256). No job and no check failed. Every check that the last release has, the candidate has too.
- `compare`, after the build and before signing. The new bundle has the engine (the UUID that the linker sets), linker, SDK and system libraries of the tested one. `release.sh` builds its own bundle, so the released file itself is not the tested one.

A run with `release` tests every scenario and both builds, also the scenarios that wait for a newer engine. Nothing in `before_engine` is excused, whatever engine the app has, and the gate refuses an app whose engine is unknown. The candidate's own `known_failures` still count. `check` names each of them with its issue, and `release.sh` shows the list again before it creates the draft, so the person who publishes knows what stays broken.

`verify` writes what the gate reads, `real-window-result.json`, into the artifact `verified-real-window-<run>-<attempt>`. It is kept for 30 days. The gate reads this file and not the green mark, because GitHub also accepts a skipped job.

A check of the candidate that was not tested, or that is missing, stops the release unless `Tests/RealWindowTests/not_tested.json` names it with a reason, an issue, a responsible person and a last day (`until`). After that day the entry stops the release, and so does an entry that is no longer needed. Two kinds of checks are never missing, because chance decides whether they exist: those that only a failed case has, and the first click on Skip Setup, as long as one scenario of the candidate has it. A round of `loop_restart` that misses the new start of the clip says nothing about Shaar: up to two of 20 rounds in a case are allowed without an entry, and `check` names them. One exception for entries: a public site decides whether it plays a video for a hosted runner. An entry with `public_site`, the name of a site in `public_sites.py`, may be there without being needed. It can only name checks of that site. In return, fullscreen must have held on at least three different sites in the run (YouTube and Vimeo count once each), so a day without network does not pass. A failure on any site stops the release. The other exception is `"needed": "sometimes"` for "the page stays fullscreen" of "two quick swipes": macOS decides in every run whether it takes the second swipe, and a repeat cannot tell a lost swipe from an app that put the page back in its window. The gate refuses this mark for every other check.

To see the result without building: `bash scripts/release.sh --real-window-run <run id> --check-only`, in a checkout of the release commit.

## The signed files before they are published

The gate tests the package that Source checks built, not the signed files. `draft_tag` tests the files of the draft itself, before anybody publishes it:

```
gh workflow run real-window.yml --ref <branch or tag of the release> -f draft_tag=v<version> \
  -f dmg_sha256=<sum> -f zip_sha256=<sum> -f appcast_sha256=<sum>
```

Only the `signed` jobs run then. Each stops unless the draft has exactly these three files with these sums (`signed_release.py`). GitHub shows a draft only to a token that may write, so one step gets the token, and that step only downloads.

- `first_start` and `first_start_macos_27` open the disk image like a download, with the question of macOS about an app from the Internet, and start the app twice (`first_start.py`).
- `upgrade_retention` and `large_upgrade` replace the last release with the signed app.
- `signed_update`: the signed app installs an update by itself, also with an unsaved page and after Not Now, and refuses a changed archive. Sparkle does not install an older app over a newer one, so the feed of the test offers the draft's own archive with a higher build number.

A published release is no draft any more, so these jobs only work before.

### People who skipped a release

Every run updates from the last release. Whoever skipped it updates straight from the one before. So start the same run once more before each release, with that version as `update_from`:

```
gh workflow run real-window.yml --ref <branch or tag of the release> -f draft_tag=v<version> \
  -f dmg_sha256=<sum> -f zip_sha256=<sum> -f appcast_sha256=<sum> -f update_from=v<release before the last>
```

`upgrade_retention`, `large_upgrade` and `signed_update` then start from that release. Only the signed app can show that the permissions of macOS and the Keychain entry survive. `update_from` also works without a draft, for example with `-f scenarios=upgrade_retention -f build=candidate`, but a candidate has an ad-hoc signature, so those checks are not tested there.

## Closing and quitting before a release

`window_endings` and `window_reopening` close windows and quit many times: with a download, with typed text, with several windows, and while a window closes. Every round has to end normally, without a report of macOS and with the ordinary pages saved. Run them with the app that will be released:

```
gh workflow run real-window.yml --ref production -f scenarios=window_endings,window_reopening -f build=candidate -f candidate_run=<Source checks run>
```

## Pictures for the website

`website_pictures` takes them from the last release, on a display with two pixels per point:

```
gh workflow run real-window.yml --ref production -f scenarios=website_pictures -f build=baseline
```

## The public update after a release

`public_update` starts the last release (`baseline` in `builds.json`), which reads its own public feed, and installs the new version from the public download. Nothing stands in for a public part:

```
gh workflow run real-window.yml --ref <branch> -f scenarios=public_update -f build=baseline
```

Run it after publishing and before `baseline` moves to the new release. It uses Check for Updates and does not wait for the automatic notice.

## The baseline after a release

Set `release` of `baseline` in `builds.json` to the new tag. `upgrade_retention`, `large_upgrade` and `signed_update` take the old version from there (`releases.py`). `update` reads the version, the archive and the signature of the last release from the public feed, so it needs no change.

Every entry under `baseline` has to be shown again by a run on the new release. Start with the candidate's own `known_failures`, and remove the entries of repaired bugs. A case of `update` starts from 0.3.3, the last release that stays open after Install and Relaunch (#3917), and keeps that version. The six entries for these cases (#3989, #4018) belong to 0.3.3, so they stay with every baseline. Its question about notifications also stays open on that Mac, so `upgrade_retention` cannot allow a website in 0.3.6 there (#4435).

## Evidence

Screenshots, window lists, page events and `results.md` are uploaded for 30 days. GitHub shows no summary over 1024 KB, so `GITHUB_STEP_SUMMARY` has only the number of checks of each job by result, and those that failed or were not tested. Every `results.md` and `GITHUB_STEP_SUMMARY` starts with a `### Build and toolchain` table (and the merged summary starts with a side-by-side `## Builds and toolchains` table). Scenarios and cases also run a sticky-modifier guard (`desktop.assert_no_modifiers`) at start and end so held modifier keys fail loudly instead of corrupting later checks. The artifacts are public: use test pages and public sites only. Raw memory dumps are removed before the upload; see [[Engine_Test_Strategy]].

## Limits

One 1024x768 display with a virtual GPU and a virtual audio input (so `getUserMedia({ audio: true })` returns a live track), without a camera or physical speakers. Several displays, a notch, real hardware and signed-in sites are not covered.

Files, printing and media:

- The runner has no printer. Printing is checked through Save as PDF in the system's panel, and through the text of the saved pages. The print test page uses Arial, because macOS turns the system font into shapes when it writes a PDF.
- There are no physical speakers. Sound is checked by decoded bytes, a rising `currentTime` and the frequency of the decoded file, not by ear.
- Each drop from Finder has two controls: the same drop in the default browser of the Mac, and a drop of an element inside the page.
- `finder_drops` judges "the page and its typed text are kept" apart from "the file is shown in a new tab", because a page that was never asked to open a file also keeps its text.
- While a tab is held, places to drop on appear at the top of the sidebar and push the list down. `sidebar_order` first measures that distance, and reports a drop that misses the edge of the row as not tested.
- The first print makes macOS ask about the local network. The helper refuses the question and keeps a picture of it.

Related: [[HTML5_Fullscreen_Video]], [[Engine_Test_Strategy]], [[CI_Pipeline]].
