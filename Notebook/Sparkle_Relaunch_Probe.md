# Sparkle relaunch probe

Issue #3917: Install and Relaunch left the old Shaar running, so Sparkle's installer waited until the user quit by hand. [[Sparkle_Update_Simulation]] never launches the old app, so it could not see this.

## Root cause

Sparkle's installer quits the app with a system quit Apple event. It reaches `-[BrowserCrApplication terminate:]`, which patch 0013 routes straight to `shaar_engine_request_quit`. Unlike Cmd-Q's `-[ARCShaarRuntime quit]`, that route has no 3.5 s fail-safe exit.

The December 18 runs on the probe host (a separate Mac used for hidden engine probes) showed that detaching the host before the quit was not the problem: with an ordinary session, production 0.3.3 quit 0.1–0.2 s after Install and Relaunch. The hang reproduced with a page whose beforeunload handler asks to stay and that the user clicked. `request_quit` calls `BeginEngineQuit`, after which `FindRegularTab` resolves no tab. The JavaScript dialog layer therefore cannot show the prompt and answers stay, and Chromium cancels the quit (`engine.quitCancelled` a few milliseconds after `engine.quitRequested`). Nobody is asked. The old app keeps running, idle in its run loop, and Sparkle keeps waiting.

The same silent cancellation hits every quit: the probe logs show it for the runtime quit that Cmd-Q uses, and a Dock-style quit event hung the same way.

## Why the app could not fix it alone

Ending the process after the cancelled quit (a first version of the fix) skips Chromium's shutdown. The probe shows the cost: when the old app is killed, a cookie set 13 s before the update is missing from build 2.

Through engine 64 no call skipped beforeunload or flushed the profile stores. The ones checked:

- `shaar_window_close` marks the window closing, so its pages' beforeunload also answers stay.
- `shaar_tab_close` shows the page's prompt, but closes every tab without a handler first.
- Tab discard refuses visible tabs and tabs with form input.
- No ABI call reaches the prefs, cookie or history store flushes.

Engine 65 (ABI 1.23, #3930) made the change: a beforeunload prompt reaches the app during a quit, and `shaar_engine_request_quit_with_options` with `SHAAR_QUIT_SKIP_BEFORE_UNLOAD` answers Leave for every prompt of the quit. See [[BeforeUnload_Quit]].

## Update sheet (#3917)

When a page asks during the quit that Sparkle's Install and Relaunch started, Shaar shows its own sheet in that page's window instead of the page's "Leave this page?" prompt: "<site> may have unsaved changes." and "Install the update and quit anyway?", with Install and Relaunch and Not Now (English and Hebrew).

- `BrowserEngine` marks a `beforeUnload` request `isUpdateRelaunch` when the runtime is quitting and the host's `updateRelaunchPending` is set. The host shares that flag through `BrowserRuntimeEvents.isUpdateRelaunchPending`, so main, mini and sign-in windows all ask this way. `JavaScriptDialogSheet` then shows the update copy.
- Install and Relaunch calls `-[ARCChromiumRuntime quitWithoutBeforeUnloadPrompts]`. The engine answers Leave for this prompt and every other one of the quit, dismisses the sheets, and shuts down normally, so cookies, prefs and history flush. The app sends no reply of its own. Only the Cmd-Q fail-safe, re-armed by that quit, can still end the process with `_exit(0)` if Chromium's shutdown stalls for 3.5 s. If the quit was cancelled while the sheet was open, Install and Relaunch starts no new quit and sends the plain Leave answer.
- On an engine before ABI 1.23 that call returns NO and the sheet answers Leave instead. Such an engine never shows a prompt during a quit, so the sheet cannot appear there; the quit stays as in #3927.
- Not Now answers Stay. Chromium cancels the quit, and `engine.quitCancelled` clears `updateRelaunchPending`. The app keeps running. Sparkle's installer is still waiting in stage 2, so the update installs when the app next quits, and Sparkle relaunches it. Sparkle's standard driver closes its status window when the app does not terminate, so nothing is left on screen. Sparkle does not call `updaterWillRelaunchApplication` again for a retry, so that later quit is ordinary and the page shows its own prompt.
- With no asking page nothing changes: the quit takes about 0.2 s and shows no sheet.

## App change from #3927

`NativeBrowserHost.prepareForUpdateRelaunch()` runs from `updaterWillRelaunchApplication`. It saves the quit snapshot and leaves the host attached, so Sparkle's quit takes the normal quit path and the run loop marks the session clean. When the engine reports that quit, the host also starts the runtime quit, which arms the Cmd-Q fail-safe for a stalled shutdown.

- The runtime's second `request_quit` returns `SHAAR_SHUTTING_DOWN`, which `-quit` treats as success before it arms the timer.
- `engine.quitCancelled` bumps the quit generation, so the timer never fires after a cancelled quit.

A cancelled quit, an aborted update or a finished update cycle clears the relaunch state, so later quits are ordinary. The workspace lock stays held until the process exits. Sparkle's installer relaunches only after it sees the old app terminate (`listenForTerminationWithCompletion`, then `finishInstallationAfterHostTermination`); the probe measured build 2 starting 30–45 ms after the old process ended.

## Probe

`scripts/probe-sparkle-relaunch.py` (stdlib only) runs a test app that `scripts/build-relaunch-test-app.sh` makes from `build/Shaar.app`:

```sh
bash scripts/bundle-app.sh --with-engine
bash scripts/build-relaunch-test-app.sh
python3 scripts/probe-sparkle-relaunch.py [--app TEST.app] [--new-app OTHER_TEST.app] \
  [--case plain|before-unload|not-now] [--evidence DIR] [--case-timeout 180] [--budget 600] \
  [--report-only [--blocking CASE]]
```

- The test app, `build/Shaar Relaunch Test.app`, is the same `ArcusisBrowser` product built with the bridge's verification setting (`SHAAR_PACKAGE_VERIFICATION_BUILD=1`), in the rest of the release bundle. Only that setting has the mock keychain. The app code, the engine and Sparkle are the same as in the release bundle.
- The probe refuses any other app before it changes or starts anything, so it can never use a login keychain. It looks for `ShaarUseMockKeychain` and `SHAAR_ENGINE_TESTING` in the executable; only a bridge with the verification setting contains them.
- It copies the bundle twice, as the old build 1 and the new build 2. Both copies get a fixture Ed25519 key, generated in pure Python, and `ShaarUseMockKeychain` in Info.plist. They use the engine-preview identity, the only one that honours `ShaarDataFolderName`, with a unique data folder.
- It serves the signed archive from a loopback appcast. The Info.plist feed stays HTTPS for `UpdateFeed`; the preference domain points Sparkle at the loopback feed.
- Before changing anything it writes a journal, `~/Library/Application Support/Shaar Relaunch Probe Recovery.json`. The journal holds a snapshot of the identity's preference domain and the folders the run creates. The run restores the whole domain at the end, which also drops keys the fixture app wrote, and the next run does so first if one was killed. It refuses to start while a Shaar Engine Preview is running.
- It seeds two loopback tabs and turns on "Warn before quitting". Each tab sets a persistent cookie, then navigates to a visited page, which adds a history visit. Chromium commits cookies about every 30 s, so a cookie set seconds before the update survives only a clean shutdown.
- It launches the old app with `scripts/sparkle_relaunch_driver.m`, compiled into a dylib and loaded with `DYLD_INSERT_LIBRARIES`. The dylib replaces Sparkle's user driver with a hidden one that chooses Install Update and then Install and Relaunch. `--interface standard` keeps Sparkle's real alerts and presses their buttons in process. The dylib only logs the app's own `terminate:`, runtime quit and engine events.
- Each case requires all of these, with no external kill:
  - the old process exits within 10 s;
  - the clean-shutdown marker no longer holds the old PID (Sparkle can start build 2, which writes its own marker, before the runner reaps the old process) and `workspace.json` still holds the seeded tabs;
  - build 2 is installed, starts after the old process ended (kernel start time) and launches from the same path;
  - the new process stays running and keeps the tabs;
  - after build 2 quits, the profile still has the cookie and the history visit.
- The `before-unload` case also clicks the visited page, which has a beforeunload handler, and answers Shaar's update sheet with Install and Relaunch. It also requires the driver to see `quitWithoutBeforeUnloadPrompts` start the quit.
- The `not-now` case answers Not Now instead. The old app must still run 10 s later, the quit must have been cancelled, and 3 s after Not Now the main queue must answer. With `--interface standard` no Sparkle window may be visible then; the default headless driver replaces Sparkle's windows, so there the count is logged but not checked. The runner then sends a quit Apple event to the exact PID, as a later quit, and the driver answers the page's ordinary prompt with Leave. From there the case requires everything above, measured from that later quit.
- The driver finds the sheets' buttons through the in-process accessibility tree. SwiftUI builds that tree only for an assistive client, so the driver sets `AXManualAccessibility` and `AXEnhancedUserInterface` on the application first; the sheets have no `NSButton`s. Shaar takes no yes to a beforeunload question in its first half second (#4252), and an earlier press is ignored, so the driver presses 0.6 s after it first sees a sheet's button. When the update sheet never comes, the driver logs every window's buttons, and the report says whether the page's own prompt was shown instead.
- Each case has one deadline (180 s). The install offer may take 60 s. The run has a budget, and an alarm fires 60 s past it.
- On failure it samples the stuck process, then stops only the exact PIDs it printed.

## Results

Runs on the probe host (December 18, engine 63):

| Build | plain | before-unload |
|---|---|---|
| 0.3.3 production (red) | pass, 0.15–0.2 s, cookie and history kept | fail: still running after the bound in every run; once killed, the cookie is lost |
| first fix, `_exit` after the cancel (dropped) | pass, 0.19 s | pass, 0.08 s, before the cookie check existed |
| #3927, 3 runs | pass, 0.17–0.19 s, cookie and history kept | fail, as 0.3.3 |

The first hosted run was workflow_dispatch 50306447633 on macos-26 (December 18). `plain` passed in 0.27 s with the cookie and the history visit kept. `before-unload` failed as expected and showed as a warning. The probe took about 1 min 50 s of the 9 min 40 s shipping job.

With the update sheet, on the probe host (December 18, engine 65; times from Install and Relaunch, or from the later quit for `not-now`):

| Build | plain | before-unload | not-now |
|---|---|---|---|
| production 51af4d74, engine 65 (red) | not run | fail: the page's own "Leave this page?" prompt instead of the update sheet; still running after the bound | fail, same reason |
| update sheet, 3 runs | pass, 0.15–0.17 s | pass, 0.82–0.85 s, cookie and history kept | pass: still running 10 s after Not Now; later quit 0.52–0.85 s, build 2 relaunched, cookie and history kept |
| update sheet, `--interface standard` | not run | pass, 0.88 s | pass, no Sparkle window after Not Now |

The `before-unload` time includes the driver's 0.25 s polling for the sheet.

Hosted workflow_dispatch 50332918475 on macos-26-arm64 (December 18): all three cases passed (`plain` 0.56 s, `before-unload` 1.02 s, `not-now` 0.9 s after the later quit), cookie and history kept. The probe took 2 min 42 s of the 13 min 17 s shipping job.

Two more hosted workflow_dispatch runs followed the review fixes. In 50343330583 `plain` (0.49 s) and `before-unload` (1.36 s) passed. `not-now` failed only because the runner read build 2's fresh clean-shutdown marker as the old app's: Sparkle started build 2 105 ms before the runner reaped the old process. The probe now compares the marker's PID. In 50349213180 all three passed (`plain` 0.75 s, `before-unload` 1.31 s, `not-now` 1.23 s), although build 2 again started before the old process was reaped.

## Where it runs

The hosted shipping stage runs the probe as `sparkle-relaunch`, after `sparkle-update` and `relaunch-test-build`, with `--budget 480 --report-only`. The test app is built when the candidate is already archived. It is built in the release products, so only the bridge compiles again, and the script puts the release products back afterwards. Evidence goes to `build/ci/shipping/sparkle-relaunch/<case>/`.

Every case is report-only, so a failure shows as a warning. `before-unload` blocked for a while after #3939, but it failed in merge groups 50354773418 and 50358362841 (both #3939) and 50361739150 (#3942) with "Shaar's update sheet never asked about the beforeunload page", the old app quitting about 40 s after Install and Relaunch. It has to pass reliably on hosted runners before it blocks again (`--blocking before-unload`). Then drop `--report-only` for the others once they have several green hosted runs.

To run it by hand on the probe host:

- Put the copy in its own checkout and use the pinned engine archive (`SHAAR_ENGINE_ARCHIVE_PATH`).
- Bundle it with `bash scripts/bundle-app.sh --with-engine`, then `bash scripts/build-relaunch-test-app.sh`.
- Run one probe at a time on that Mac.

Never run it on a Mac you use for work: it launches the app and registers bundles with Launch Services, and unregisters them afterwards.

The probe cannot cover these:

- the release executable itself, which differs from the test app in the bridge's verification setting;
- Developer ID signing, notarization and Gatekeeper on the relaunched copy;
- a beforeunload page in a background tab, or several asking pages;
- quits that stall in Chromium without a cancellation. The fail-safe covers those, but no case forces one.

`AppUpdater` conforms to `SPUStandardUserDriverDelegate` so scheduled updates discovered during the launch splash or first-run setup wait until `markBrowserWindowVisible()` runs in `showBrowserWindows()`, and manual update windows opened before reveal are brought forward once the browser window appears (#3989). If the app is inactive when the browser window becomes visible, presentation waits for `NSApplication.didBecomeActiveNotification` instead of stealing focus, and stale asynchronous `WillHandle(false, ...)` callbacks are ignored when quitting or after the update cycle aborts or finishes.

Related: [[Quit_Exit_Verification]], [[Session_Durability]], [[Releasing]].
