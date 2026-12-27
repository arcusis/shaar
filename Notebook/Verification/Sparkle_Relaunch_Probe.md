# Sparkle relaunch probe

Sparkle requests termination through a system quit event. A page can cancel termination through `beforeunload`. This probe checks that **Install and Relaunch** ends the running Shaar, keeps tabs, cookies and history, and starts the new version. [[Sparkle_Update_Simulation]] never starts the old app, so it cannot check this.

## Update sheet

When a page asks during the quit that Sparkle's Install and Relaunch started, Shaar shows its own sheet in that page's window instead of the page's "Leave this page?" prompt: "<site> may have unsaved changes." and "Install the update and quit anyway?", with Install and Relaunch and Not Now (English and Hebrew).

- `BrowserEngine` marks a `beforeUnload` request `isUpdateRelaunch` when the runtime is quitting and the host's `updateRelaunchPending` is set. The host shares that flag through `BrowserRuntimeEvents.isUpdateRelaunchPending`, so main, mini and sign-in windows all ask this way. `JavaScriptDialogSheet` then shows the update copy.
- Install and Relaunch calls `-[ARCChromiumRuntime quitWithoutBeforeUnloadPrompts]`. The engine answers Leave for this prompt and every other one of the quit, dismisses the sheets, and shuts down normally, so cookies, prefs and history flush. The app sends no reply of its own. Only the Cmd-Q fail-safe, re-armed by that quit, can still end the process with `_exit(0)` if Chromium's shutdown stalls for 3.5 s. If the quit was cancelled while the sheet was open, Install and Relaunch starts no new quit and sends the plain Leave answer.
- On an engine before ABI 1.23 that call returns NO and the sheet answers Leave instead.
- Not Now answers Stay. Chromium cancels the quit, and `engine.quitCancelled` clears `updateRelaunchPending`. The app keeps running. Sparkle's installer is still waiting in stage 2, so the update installs when the app next quits, and Sparkle relaunches it. Sparkle's standard driver closes its status window when the app does not terminate, so nothing is left on screen. Sparkle does not call `updaterWillRelaunchApplication` again for a retry, so that later quit is ordinary and the page shows its own prompt.
- With no asking page nothing changes: the quit takes about 0.2 s and shows no sheet.

## Preparing the quit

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

## Where it runs

The hosted shipping stage runs the probe as `sparkle-relaunch`, after `sparkle-update` and `relaunch-test-build`, with `--budget 480 --report-only`. The test app is built when the candidate is already archived. It is built in the release products, so only the bridge compiles again, and the script puts the release products back afterwards. Evidence goes to `build/ci/shipping/sparkle-relaunch/<case>/`.

Every case is report-only, so a failure shows as a warning. A case blocks only when the command names it with `--blocking`; drop `--report-only` once the cases pass reliably on hosted runners.

To run it by hand on a Mac kept for probes:

- Put the copy in its own checkout and use the pinned engine archive (`SHAAR_ENGINE_ARCHIVE_PATH`).
- Bundle it with `bash scripts/bundle-app.sh --with-engine`, then `bash scripts/build-relaunch-test-app.sh`.
- Run one probe at a time.

Never run it on a Mac you use for work: it launches the app and registers bundles with Launch Services, and unregisters them afterwards.

The probe cannot cover these:

- the release executable itself, which differs from the test app in the bridge's verification setting;
- Developer ID signing, notarization and Gatekeeper on the relaunched copy;
- a beforeunload page in a background tab, or several asking pages;
- quits that stall in Chromium without a cancellation. The fail-safe covers those, but no case forces one.

`AppUpdater` conforms to `SPUStandardUserDriverDelegate` so scheduled updates discovered during first-run setup wait until `markBrowserWindowVisible()` runs in `showBrowserWindows()`, and manual update windows opened before reveal are brought forward once the browser window appears. If the app is inactive when the browser window becomes visible, presentation waits for `NSApplication.didBecomeActiveNotification` instead of stealing focus, and stale asynchronous `WillHandle(false, ...)` callbacks are ignored when quitting or after the update cycle aborts or finishes.

Related: [[Quit_Exit_Verification]], [[Session_Durability]], [[Releasing]].
