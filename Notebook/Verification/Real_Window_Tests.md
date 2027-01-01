# Real-window tests

Other engine and application checks use a hidden verification bundle and may simulate macOS events. These tests run the **shipping app** in a visible window on a GitHub-hosted macOS runner, with real mouse and keyboard events (#3974).

## Execution model

`.github/workflows/real-window.yml` selects builds and splits the scenarios into macOS shards per build so every job finishes well within its 90-minute limit and side effects stay isolated:

- `core`: `fullscreen`, `fullscreen_trace`, `launch`, `windows`, `public_sites`
- `prompts`: `dialogs`, `payments`, `notifications`, `permissions`, `screen_sharing` (`notifications` runs before `permissions`; `screen_sharing` runs last because it restarts `tccd`)
- `notifications_refused`: isolated denial of the single macOS notification prompt
- `notifications_late`: isolated delayed response to the same prompt
- `state`: `session`, `profiles`, `private_windows`
- `stored_data`: `extensions`, `clear_history`, `clear_site_data`, `long_history`, `history_import`
- `history_page`: isolated three-year history fixture
- `updates`: `update`, `upgrade_retention` (isolated because update cases swap the app bundle)
- `update_window`: separate launches for each startup phase
- `large_upgrade`: one scenario, because it starts the app about eighteen times with 1,000 tabs and swaps the app bundle
- `files`: `upload`, `finder_drops`, `downloads`, `sidebar_order`
- `documents`: `pdf_viewer`, `printing`, `save_and_open`, `certificate_and_media` (`pdf_viewer` runs before `printing` so the one-time local-network prompt is checked there first)
- `opening`: `finder_open_with`, `open_from_other_apps` (the second one makes Shaar the default browser, so it runs last)
- `windows`: `file_tab_relaunch`, `signin_popups`, `multiple_windows`, `links_and_mini_windows`, `move_between_windows`
- `close_window_question`: one scenario, which starts each of its 23 cases with a new profile
- `close_window_time`: one scenario, which opens windows with 100 and with 300 pages
- `tabs`: `launch_shortcuts`, `tab_order`, `hidden_pages`, `sidebar_drops`, `tab_names`
- `long_sidebar`: drag operations in high-tab-count sidebars
- `spaces_overview`: slow drags after restoring saved sessions
- `panels`: `command_panel_clicks`
- `panel_input`: `panel_typing`, `panel_return`, `site_controls_low_screen`, `share_panel`, `floating_find_mouse`, `find_history_state`, `localhost_error_pill`
- `keyboard`: `popup_keyboard`, `location_answers`, `page_keyboard`, `early_keys`
- `temporary_pages`: isolated wait for other tabs to sleep
- `setup`: `setup_clicks`, `install_notice`, `start_inherited`, `ai_agents`
- `calls`: `call_with_sharing`
- `private_commands`: `private_settings`, `private_output`, `private_sidebar`, `private_site_data`
- `engine`: `page_menu`, `page_source`, `bluetooth_question`, `passkey_window`, `new_window_links`, `local_program`
- `page_requests`: `tab_comes_forward`, `certificate_choice`, `space_questions` (`certificate_choice` makes a certificate and a keychain for the run and deletes the keychain afterwards)
- `muted_tabs`: isolated wait for tab sleep
- `agents`: `agent_pages`, `agent_tabs` (`agent_tabs` waits up to nine minutes for a tab to sleep)
- `agent_tools`: `agent_start`, `agent_organize`, `agent_page_tools` (the final scenario waits for recording expiry and takes about 11 minutes)
- `floating_video`: `pip_return_cases`, `floating_video_cases`
- `departures`, `space_that_closes`, `video_space_order`: one scenario each, because their rounds take most of the time limit. `space_that_closes` may take 120 minutes instead of 90
- `fullscreen_rounds`, `fullscreen_rounds_more`: five and four fullscreen rounds respectively
- `own_fullscreen_window`, `own_window_departures`, `own_window_rounds`: dedicated fullscreen window cases across three shards
- `loop_restart`: `jumping_clip`, `loop_restart`
- `intermittent`: `intermittent_rounds` (20 rounds of quitting after a cancelled print, #4017, and 20 rounds of typing an address after a dialog, #4026)
- `popup_blank_repeats`: one scenario with 100 popups
- `signin_popup_rounds` runs only when named. It opens 500 cross-origin sign-in windows in succession. Each must report document and field focus, take the entire first input without a click and close with Command-W.
- `panel_click_rounds`, `drag_rounds`, `early_keys_rounds`: measurements that run only when they are named
- `window_endings`, `window_reopening`: closing windows and quitting many times, before a release and only when they are named
- `website_pictures`: takes the pictures for the website, only when it is named
- `pane_sizes`: one scenario, because it changes the pane about a hundred times
- `webkit_change`: `webkit_failed_pages`, `webkit_engine_change`
- `webkit_pages`, `webkit_page_media`: the cases of pages in the macOS web engine, cut in two
- `webkit_video`: `webkit_protected_video`, `webkit_public_sites`, `webkit_public_music`. They run only when they are named, because they need public servers that others run
- `many_tabs`: isolated wait for tab sleep
- `profile_start`: a measurement that runs only when it is named

### Job length

GitHub runs 50 macOS jobs of an account at once, and a full run of both builds has 98. The longest take almost half an hour. `shards_for` starts the longest first, by `MINUTES` in `select_runs.py`.

Before you cut a long scenario, check that each case that moves starts with a new profile and needs nothing that an earlier case left on the Mac. The first file keeps the cases and runs all that no other file names, so a new case cannot get lost. Name the new files in `SPLIT` and in `SHARDS`.

Each shard installs the app into `/Applications`, then `scripts/real_window/run.py` runs its scenarios. Each scenario starts with a reset loopback server, a deleted profile and the first-run window. After the macOS jobs finish, an Ubuntu `verify` job (`scripts/real_window/verify_shards.py`) downloads all shard artifacts and checks merged completeness across every build.

- `baseline` is the last release, from its published disk image. `Tests/RealWindowTests/builds.json` names it, and this is the only place that changes after a release ("Post-release baseline").
- `candidate` is the shipping bundle of a "Source checks" run (`ci-shipping-*` artifact, kept for seven days). `builds.json` names the run; `null` means the newest successful production run. The `select` job chooses the run once, so all jobs test the same app. It has an ad-hoc signature, so signing, notarization and Gatekeeper are not covered.

Only nightly and manual runs start this workflow. Pull requests run the Python tests of the scenarios in Source checks. A manual run chooses the scenarios, the build, the candidate run and the runner (`macos-26` by default, or `xcode-27`):

```sh
gh workflow run real-window.yml -f scenarios=fullscreen,windows -f build=candidate -f candidate_run=<run id> -f runner=macos-26
```

To test a branch, first build its shipping candidate by hand and pass that run number to the window workflow.

```sh
gh workflow run source-checks.yml --ref <branch>
gh workflow run real-window.yml --ref <branch> -f scenarios=<names> -f build=candidate -f candidate_run=<run id of Source checks>
```

The name of a run in the Actions list says what it was for: `-f reason="check 0.3.7 before the release"`. Without a reason it names the draft, the release check, the chosen scenarios or all scenarios.

The candidate can have another engine than the branch pins, for example in a pull request that changes `pin.json`: production has no build with the new engine yet. Such a run says nothing about the new engine. `verify` compares the two, says so at the top of the run and fails. Start the workflow by hand on that branch, with the Source checks run of the branch as `candidate_run`. When you choose a candidate with another engine on purpose, the run only warns.

`CI required` does not wait for this workflow. A release needs a run with `-f release=true`; see "Release gate".

`NEEDS_ENGINE` in `select_runs.py` names the engine that a scenario needs. A run of all scenarios leaves such a scenario out, with a notice, until `ThirdParty/ChromiumEngine/pin.json` pins that engine. A scenario that you name always runs, and a release run leaves out none. Before you pin the engine, run these scenarios against the last release and add what it fails to `builds.json`.

`ONLY_BY_NAME` in `select_runs.py` names the scenarios that only measure, and those that need public servers of others. No run of all scenarios has them, also no release run.

The scripts take over the screen and delete the app's profile, so they refuse to run outside GitHub Actions. A single case called from a Python shell refuses too: files outside a run's own folder, such as those in Downloads, are deleted only through `desktop.remove`, and a unit test finds every other call that deletes.

After its last scenario each job looks at the crash reports of macOS, about the app, its command line tool and all helpers (`crash_reports.py`). Every scenario has the check "no program of the app crashes", and a report counts for the scenario that ran at the time of the crash. Only the reason and the stacks go into the evidence, as `crash-<name>.json`.

Beside it, `log-<name>.json` has the last log lines of the app, its helpers and the kernel, without paths and addresses, and the memory of the Mac. In a released build a crash is noted and does not count. In an update test, the UUID in the report tells whether the crashed program belongs to the build under test. A report that does not tell counts. The step that withholds memory dumps deletes raw reports.

A job that is stopped, by its time limit or by hand, has a failed check "every scenario runs to its end" that names the scenario it was in.

## Evidence boundaries

- `desktop.swift` posts `CGEvent`s at the HID level, so they take the same path as a mouse and keyboard.
- Results come from outside the app: screenshots and their pixels, the window list (`CGWindowList`), the accessibility tree, and what the test page reports to a loopback server. The shipping app has no test hook.
- Positions in a page are found by moving the mouse over it and comparing the screen position with the one the page reports. The window position that the browser tells the page is not trusted.
- `appkit_trace.py` reads the AppKit notifications and the window state that the app receives, with `dtrace`. This works because the runners have System Integrity Protection switched off. It slows the app, so no check runs while it is on.

When a website makes macOS ask for a permission, `desktop.dismiss_system_prompt()` answers Don't Allow. An open prompt takes the keyboard, and every later step would fail.

The `permissions` scenario uses one temporary keychain from the first launch through the last quit. This keeps a login keychain question about Chromium Safe Storage from taking Command-T on relaunch. The runner restores its default keychain and search list and removes the temporary keychain afterwards.

In `notifications_refused`, check whether macOS asks again before clearing banners. A Tips banner can cover Site Controls while the accessibility tree still shows an enabled button. The scenario waits for Notification Center to leave the toolbar before clicking the button once.

On some cold starts the first click on Skip Setup does nothing. The helper repeats it once and keeps the app's thread stacks in `ignored-clicks.json`. `session/first-clicks.json` holds what macOS counted before and after each of these clicks. If macOS did not count both the press and the release, the hosted Mac lost the click. If it did and the window stayed open, "first-run setup closes on the first click that reaches the Mac" fails. An app that does not quit fails its scenario and is then stopped, so the next scenario still runs.

Command-W closes whatever has the keyboard. `browser.close_window(id)` first brings exactly that window forward, checks the window order and the keyboard, and presses nothing when either is wrong. Do not click a popup's title bar to focus it: most of it is the address field, which opens the address panel, and the app ignores Command-W while that panel is open.

`close_window_time` starts the timer just before posting Shift-Command-W. The same helper checks the target window in WindowServer every 10 ms after sending the shortcut. This excludes helper launch time. The window must disappear or become fully transparent in under 500 ms. Page reports use the same uptime clock and can arrive later.

In `agent_pages`, the never-shown tab keeps its own event log because a secondary loopback request can fail under isolation. Both frames use inline documents. One has the page's origin and one has an opaque sandboxed origin. The test waits for both frames to report their geometry and checks the target and trusted flag of each new click through the agent tool.

Reading the accessibility tree switches on Chromium's accessibility mode, as a screen reader does. In Profiles, the horizontal profile strip and the vertical form overlap along the x-axis. Scroll the area containing the requested control.

## Input delivery and retry policy

If the first-run window times out before a scenario starts, the harness stops the app, resets the disposable profile and launches once more. Crash collection covers both launches. The summary and `retries.json` record the retry. A second timeout fails the scenario. Once the scenario starts, no assertion gets a retry.

A hosted Mac sometimes loses a click of the test tool, or only its release, and then believes that the button is held. `desktop.click()` therefore reads how often macOS counted the press and the release:

- If neither event registered, retry the click once.
- If only the release is missing, repeat the release alone to prevent a duplicate click.
- If both events registered, preserve the result. Ignored clicks remain application failures.

If macOS does not count the repeated part either, the round or the case is "not tested" (`ClickNotCounted`). `results.md` and `results.json` say how many clicks were lost. In `fullscreen_rounds` such a stop still counts as a failed round. The first click on Skip Setup, a right-click, a click with Shift or with a shortcut, a prepared click, `drag_then_key()` and `drag_and_watch()` are not repeated.

`desktop.drag()` and `desktop.drag_on()` count the same way and let go once more when only the release is missing. Otherwise the dragged item remains attached until the next release. Never replay a drag that already started.

`desktop.type()` ends only when macOS has counted all letters. When an address is not complete after two seconds, `type_address()` looks for ten more. If the rest comes late, the case goes on and `results.md` says so. If it never comes, the case fails and says how many letters macOS counted: if it counted all of them the app lost them, otherwise the test tool did.

## Reliable assertions

- A floating window in the window list is no proof that the user sees the video. `Departure.check_drawn` looks for the colour of the test clip in the picture of the screen, and `Departure.check_above_dock` compares the video's lower edge with the visible screen area.
- A round keeps what the page reported (`round n-page.json`), the Spaces and windows (`round n-macos.jsonl`) and their order with times (`round n-order.json`). The Spaces come from functions of macOS that are not public, through `desktop.watch(everywhere=True)`.
- A check that depends on a moment that the test can miss counts as "not tested" when it missed it, never as passed.
- The test server keeps what the pages report until the scenario ends. A new profile does not clear it. If an earlier case used a page with the same name, `site.events()` and `site.wait()` need `since`.
- Hosted Macs have Reduce Motion on, which switches off the animations of Shaar. `reduce_motion.py` switches the setting off where the time matters, checks that macOS reports it, and puts the old value back.
- A fix can make a button larger than what is drawn. Measure near misses from the text or shape in a picture of the screen, because the accessibility frame grows with the button.
- macOS asks some questions, such as the one about Bluetooth, only once per app. A scenario that needs the question makes macOS forget the answer before each case, on GitHub Actions only.
- The `webkit_*` scenarios need a local page that belongs in the macOS web engine. The test server answers under two names, which are two sites for the browser: `page_engine.py` adds `127.0.0.1` under Your sites in Settings, and `localhost` stays in Chromium as the control.
- `steps.py` holds `Case`, which names the checks and pictures of one case, and `run_cases`, which runs them one after the other so that a case that stops does not hide the next.
- A new user has one Space. A case that needs a second one with a profile of its own gets it from `two_spaces.py`, which adds it to the saved windows and starts the app again. 0.3.6 and older had it from the start.

## Add a scenario

1. Add `scripts/real_window/scenarios/<name>.py` with `def run(browser: Browser, evidence: Evidence) -> None`. Register the scenario in `SHARDS` in `scripts/real_window/select_runs.py` (otherwise it falls into an `extra` shard) and update the shard test in `Tests/RealWindowTests/test_real_window.py`.
2. Put test pages in `Tests/RealWindowTests/pages/` and include `/report.js`, which reports clicks, keys, focus, size and fullscreen.
3. Use `browser.open`, `browser.click_page` and `browser.click_control` to act, and `check` of a `steps.Case` to record a result. Take a screenshot before, during and after.
4. Add a control: the same steps in a case where the bug cannot happen. It shows that the check can pass.
5. Use `not_tested` when the runner or a public site stops the test. It is never counted as a pass.
6. A released app looks for updates and opens a window when there is a newer version, which takes the keyboard from the page. So every new profile gets Sparkle's setting `SUEnableAutomaticChecks` = NO, also where a scenario starts an older version first. A scenario that needs the check goes into `LOOK_FOR_UPDATES` in `scripts/real_window/run.py`. Builds of a branch have no update feed and never look.

## Scenario coverage

Each module in `scripts/real_window/scenarios` documents its assertions. Compare timings without explicit thresholds only across builds in the same run.

## Proposed browser integration coverage matrix

Shaar shows Chromium pages in its own windows, so faults can sit between engine code and those windows, which Chromium's own tests do not run. A map could list every method of `content::WebContentsDelegate` and every feature that Chromium serves outside it, such as permission prompts, choosers, passkeys, payments and sharing. Each line would name its scenario, a manual check, or why a page on a Mac cannot reach it. With a check in the engine build, a new Chromium version could not add a method without a line (#3974).

## Known failures

`known_failures` in `builds.json` maps a check (`<case> / <check>`) to the issue that describes it. A listed check must fail: if it passes, degrades to `not tested`, or is never checked on a full run, the run fails. On sharded full runs, the `verify` job enforces this across the merged shard results for each build. This keeps proof that a check can see its bug. Remove the entry when a build with the fix becomes the baseline.

A pull request that adds a check says what the last release does with it, because a failure without an entry turns the baseline of every later full run red. Before the merge, run its scenarios on both builds and enter each line that the baseline fails, with its issue. Enter only lines that a run has shown:

```sh
gh workflow run real-window.yml --ref <branch> -f scenarios=<scenarios> -f build=both
```

A run with `build=candidate` is not enough. No unit test looks for a missing entry, because many names of checks and cases are put together while the scenario runs.

`only_with_scenario` holds the known failures of a scenario that a full run can leave out, such as one that waits for an engine. They count only in a run that has the scenario.

A run where every check is `not tested` (zero passes and zero failures) also fails.

A bug that does not happen every time goes in `intermittent_failures`, where a pass is accepted too. `round n` in a name stands for any round, in `known_failures` for every round.

The candidate is allowed to fail two things only:

- A known limit that has its own issue and does not hold up a release goes in its `known_failures`. The run turns red when it starts to pass.
- `before_engine` holds what a newer engine repairs, under the number of that engine. It counts only while the tested app has an older one. The app says which one it has in `Contents/Resources/ChromiumEngine/pin.json`. With the new engine, when the app does not say, or in a release run, the same failures are red. Remove the block once that engine is pinned.

Every other bug keeps the run of the candidate red until it is gone.

## Release gate

`release.sh --upload` needs `--real-window-run <run id>`. `scripts/real_window/release_gate.py` reads the run in two steps:

- `check`, before the build. The run is a successful manual run on `production`, started with `release`, for the commit being released. The candidate's package is the one that Source checks built from that commit after the push to `production` (same SHA-256). No job and no check failed. Every check that the last release has, the candidate has too.
- `compare`, after the build and before signing. The new bundle has the engine (the UUID that the linker sets), linker, SDK and system libraries of the tested one. `release.sh` builds its own bundle, so the released file itself is not the tested one.

A run with `release` tests every scenario and both builds, also the scenarios that wait for a newer engine. Nothing in `before_engine` is excused, whatever engine the app has, and the gate refuses an app whose engine is unknown. The candidate's own `known_failures` still count. `check` names each of them with its issue, and `release.sh` shows the list again before it creates the draft, so the person who publishes knows what stays broken.

`verify` writes what the gate reads, `real-window-result.json`, into the artifact `verified-real-window-<run>-<attempt>`. It is kept for 30 days. The gate reads this file and not the green mark, because GitHub also accepts a skipped job.

A check of the candidate that was not tested, or that is missing, stops the release unless `Tests/RealWindowTests/not_tested.json` names it with a reason, an issue, a responsible person and a last day (`until`). After that day the entry stops the release, and so does an entry that is no longer needed. Two kinds of checks are never missing, because chance decides whether they exist: those that only a failed case has, and the first click on Skip Setup, as long as one scenario of the candidate has it.

A round of `loop_restart` that misses the new start of the clip says nothing about Shaar: up to two of 20 rounds in a case are allowed without an entry, and `check` names them. One exception for entries: a public site decides whether it plays a video for a hosted runner. An entry with `public_site`, the name of a site in `public_sites.py`, may be there without being needed. It can only name checks of that site.

In return, fullscreen must have held on at least three different sites in the run (YouTube and Vimeo count once each), so a day without network does not pass. A failure on any site stops the release. The other exception is `"needed": "sometimes"` for "the page stays fullscreen" of "two quick swipes": macOS decides in every run whether it takes the second swipe, and a repeat cannot tell a lost swipe from an app that put the page back in its window. Only five other checks may use this mark when macOS verifiably rejects the ad hoc helper (#4627), and the signed run must pass all five — second alert persistence, 60-second persistence, click delivery, tab activation and keyboard focus.

To see the result without building: `bash scripts/release.sh --real-window-run <run id> --check-only`, in a checkout of the release commit.

## Signed artifact checks before publication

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

## Website screenshots

`website_pictures` takes them from the last release, on a display with two pixels per point:

```
gh workflow run real-window.yml --ref production -f scenarios=website_pictures -f build=baseline
```

## Post-release update check

`public_update` starts the last release (`baseline` in `builds.json`), which reads its own public feed, and installs the new version from the public download. Nothing stands in for a public part:

```
gh workflow run real-window.yml --ref <branch> -f scenarios=public_update -f build=baseline
```

Run it after publishing and before `baseline` moves to the new release. It uses Check for Updates and does not wait for the automatic notice.

## Post-release baseline

Set `release` of `baseline` in `builds.json` to the new tag. `upgrade_retention`, `large_upgrade` and `signed_update` take the old version from there (`releases.py`). `update` reads the version, the archive and the signature of the last release from the public feed, so it needs no change.

Every entry under `baseline` has to be shown again by a run on the new release. Start with the candidate's own `known_failures`, and remove the entries of repaired bugs. A case of `update` starts from 0.3.3, the last release that stays open after Install and Relaunch (#3917), and keeps that version. The six entries for these cases (#3989, #4018) belong to 0.3.3, so they stay with every baseline. Its question about notifications also stays open on that Mac, so `upgrade_retention` cannot allow a website in 0.3.6 there (#4435).

## Evidence

Screenshots, window lists, page events and `results.md` are uploaded for 30 days. GitHub shows no summary over 1024 KB, so `GITHUB_STEP_SUMMARY` has only the number of checks of each job by result, and those that failed or were not tested. Every `results.md` and `GITHUB_STEP_SUMMARY` starts with a `### Build and toolchain` table (and the merged summary starts with a side-by-side `## Builds and toolchains` table).

Scenarios and cases also run a sticky-modifier guard (`desktop.assert_no_modifiers`) at start and end so held modifier keys fail loudly instead of corrupting later checks. The artifacts are public: use test pages and public sites only. Raw memory dumps are removed before the upload; see [[Engine_Test_Strategy]].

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
