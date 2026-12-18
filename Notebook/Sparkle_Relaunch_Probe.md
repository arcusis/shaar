# Sparkle relaunch probe

Issue #3917: Install and Relaunch left the old Shaar running, so Sparkle's installer waited until the user quit by hand. [[Sparkle_Update_Simulation]] never launches the old app, so it could not see this.

## Root cause

Sparkle's installer quits the app with a system quit Apple event. It reaches `-[BrowserCrApplication terminate:]`, which patch 0013 routes straight to `shaar_engine_request_quit`. Unlike Cmd-Q's `-[ARCShaarRuntime quit]`, that route has no 3.5 s fail-safe exit.

The December 18 runs on the office Mac mini showed that detaching the host before the quit was not the problem: with an ordinary session, production 0.3.3 quit 0.1–0.2 s after Install and Relaunch. The hang reproduced with a page whose beforeunload handler asks to stay and that the user clicked. `request_quit` calls `BeginEngineQuit`, after which `FindRegularTab` resolves no tab. The JavaScript dialog layer therefore cannot show the prompt and answers stay, and Chromium cancels the quit (`engine.quitCancelled` a few milliseconds after `engine.quitRequested`). Nobody is asked. The old app keeps running, idle in its run loop, and Sparkle keeps waiting.

The same silent cancellation hits every quit: the probe logs show it for the runtime quit that Cmd-Q uses, and a Dock-style quit event hung the same way.

## Why the app cannot fix it alone

Ending the process after the cancelled quit (a first version of the fix) skips Chromium's shutdown. The probe shows the cost: when the old app is killed, a cookie set 13 s before the update is missing from build 2.

No existing call skips beforeunload or flushes the profile stores. The ones checked:

- `shaar_window_close` marks the window closing, so its pages' beforeunload also answers stay.
- `shaar_tab_close` shows the page's prompt, but closes every tab without a handler first.
- Tab discard refuses visible tabs and tabs with form input.
- No ABI call reaches the prefs, cookie or history store flushes.

The engine therefore has to change. Preferred: let a beforeunload prompt reach the app during a quit.

- The engine resolves the tab for a beforeunload dialog, and accepts its reply, while `EngineQuitRequested`.
- It bumps the ABI minor so the app knows the prompts will come.
- The app then shows its own prompt in that window: "<site> may have unsaved changes. Quit and install the update anyway?", with Install and Relaunch and Not Now. Install accepts, and Chromium finishes a normal shutdown. Not Now answers stay; the host clears the relaunch, and Sparkle installs at the next quit.
- This also fixes the silent cancellation for Cmd-Q and the Dock.

The alternative is a new quit call that skips unload handlers, built on Chromium's session-end shutdown (to confirm in the engine tree). It cannot name the site, so the prompt would be generic.

## App change shipped now

`NativeBrowserHost.prepareForUpdateRelaunch()` runs from `updaterWillRelaunchApplication`. It saves the quit snapshot and leaves the host attached, so Sparkle's quit takes the normal quit path and the run loop marks the session clean. When the engine reports that quit, the host also starts the runtime quit, which arms the Cmd-Q fail-safe for a stalled shutdown.

- The runtime's second `request_quit` returns `SHAAR_SHUTTING_DOWN`, which `-quit` treats as success before it arms the timer.
- `engine.quitCancelled` bumps the quit generation, so the timer never fires after a cancelled quit.

A cancelled quit, an aborted update or a finished update cycle clears the relaunch state, so later quits are ordinary. The workspace lock stays held until the process exits. Sparkle's installer relaunches only after it sees the old app terminate (`listenForTerminationWithCompletion`, then `finishInstallationAfterHostTermination`); the probe measured build 2 starting 30–45 ms after the old process ended.

## Probe

`scripts/probe-sparkle-relaunch.py` (stdlib only) takes an engine-bundled `Shaar.app`:

```sh
python3 scripts/probe-sparkle-relaunch.py --app build/Shaar.app [--new-app OTHER.app] \
  [--case plain|before-unload] [--evidence DIR] [--case-timeout 180] [--budget 600] [--report-only]
```

- It copies the bundle twice, as the old build 1 and the new build 2. Both copies get a fixture Ed25519 key, generated in pure Python, and `LSEnvironment` `SHAAR_ENGINE_TESTING=1` for the mock keychain. They use the engine-preview identity, the only one that honours `ShaarDataFolderName`, with a unique data folder.
- It serves the signed archive from a loopback appcast. The Info.plist feed stays HTTPS for `UpdateFeed`; the preference domain points Sparkle at the loopback feed.
- Before changing anything it writes a journal, `~/Library/Application Support/Shaar Relaunch Probe Recovery.json`. The journal holds a snapshot of the identity's preference domain and the folders the run creates. The run restores the whole domain at the end, which also drops keys the fixture app wrote, and the next run does so first if one was killed. It refuses to start while a Shaar Engine Preview is running.
- It seeds two loopback tabs and turns on "Warn before quitting". Each tab sets a persistent cookie, then navigates to a visited page, which adds a history visit. Chromium commits cookies about every 30 s, so a cookie set seconds before the update survives only a clean shutdown.
- It launches the old app with `scripts/sparkle_relaunch_driver.m`, compiled into a dylib and loaded with `DYLD_INSERT_LIBRARIES`. The dylib replaces Sparkle's user driver with a hidden one that chooses Install Update and then Install and Relaunch. `--interface standard` keeps Sparkle's real alerts and presses their buttons in process. The dylib only logs the app's own `terminate:`, runtime quit and engine events.
- Each case requires all of these, with no external kill:
  - the old process exits within 10 s;
  - the clean-shutdown marker is gone and `workspace.json` still holds the seeded tabs;
  - build 2 is installed, starts after the old process ended (kernel start time) and launches from the same path;
  - the new process stays running and keeps the tabs;
  - after build 2 quits, the profile still has the cookie and the history visit.
- The `before-unload` case also clicks the visited page, which has a beforeunload handler.
- Each case has one deadline (180 s). The install offer may take 60 s. The run has a budget, and an alarm fires 60 s past it.
- On failure it samples the stuck process, then stops only the exact PIDs it printed.

## Results

Runs on the mini (December 18, engine 63):

| Build | plain | before-unload |
|---|---|---|
| 0.3.3 production (red) | pass, 0.15–0.2 s, cookie and history kept | fail: still running after the bound in every run; once killed, the cookie is lost |
| first fix, `_exit` after the cancel (dropped) | pass, 0.19 s | pass, 0.08 s, before the cookie check existed |
| this change, 3 runs | pass, 0.17–0.19 s, cookie and history kept | fail, as 0.3.3 |

The `before-unload` case stays red until the engine change above lands.

The first hosted run was workflow_dispatch 50306447633 on macos-26 (December 18). `plain` passed in 0.27 s with the cookie and the history visit kept. `before-unload` failed as expected and showed as a warning. The probe took about 1 min 50 s of the 9 min 40 s shipping job.

## Where it runs

The hosted shipping stage runs the probe as `sparkle-relaunch`, after `sparkle-update`, on the candidate `build/Shaar.app`, with `--budget 480 --report-only`. Failures show as warnings, and evidence goes to `build/ci/shipping/sparkle-relaunch/<case>/`.

The step is report-only until both of these hold:

- it has several green hosted runs;
- the engine change makes `before-unload` pass.

Then drop `--report-only`.

On the mini:

- Put the copy in its own checkout and use the pinned engine archive (`SHAAR_ENGINE_ARCHIVE_PATH`).
- Bundle it with `bash scripts/bundle-app.sh --with-engine` through `shaar-heavy`.
- Run the probe while holding the shared `~/.shaar-probe-lock` (a `mkdir` mutex).

Never run it on a laptop: it launches the app and registers bundles with Launch Services, and unregisters them afterwards.

The probe cannot cover these:

- Developer ID signing, notarization and Gatekeeper on the relaunched copy;
- a beforeunload page in a background tab;
- quits that stall in Chromium without a cancellation. The fail-safe covers those, but no case forces one.

Related: [[Quit_Exit_Verification]], [[Session_Durability]], [[Releasing]].
