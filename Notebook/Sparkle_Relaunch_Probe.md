# Sparkle relaunch probe

Issue #3917: Install and Relaunch left the old Shaar running, so Sparkle's installer waited until the user quit by hand. [[Sparkle_Update_Simulation]] never launches the old app, so it could not see this.

## Root cause

Sparkle's installer quits the app with a system quit Apple event. It reaches `-[BrowserCrApplication terminate:]`, which patch 0013 routes straight to `shaar_engine_request_quit`. Unlike Cmd-Q's `-[ARCShaarRuntime quit]`, that route has no 3.5 s fail-safe exit.

The December 18 runs on the office Mac mini showed that detaching the host before the quit was not the problem: with an ordinary session, production 0.3.3 quit 0.1–0.2 s after Install and Relaunch. The hang reproduced with a page whose beforeunload handler asks to stay and that the user clicked. `request_quit` calls `BeginEngineQuit`, after which `FindRegularTab` resolves no tab. The JavaScript dialog layer therefore cannot show the prompt and answers stay, and Chromium cancels the quit (`engine.quitCancelled` a few milliseconds after `engine.quitRequested`). Nobody is asked. The old app keeps running, idle in its run loop, and Sparkle keeps waiting.

The same silent cancellation hits every quit: the probe logs show it for the runtime quit that Cmd-Q uses, and a Dock-style quit event hung the same way. This change does not alter that engine behaviour.

## Fix

`NativeBrowserHost.prepareForUpdateRelaunch()` runs from `updaterWillRelaunchApplication`. It saves the quit snapshot, marks the session clean, and leaves the host attached. When Sparkle's quit reaches the engine, the host also starts the runtime quit, which arms the Cmd-Q fail-safe. If the engine cancels that quit, the host ends the process, because no person cancelled it. The quit confirmation ("Warn before quitting") is not involved: it belongs to the Cmd-Q menu action only.

## Probe

`scripts/probe-sparkle-relaunch.py` (stdlib only) takes an engine-bundled `Shaar.app`:

```sh
python3 scripts/probe-sparkle-relaunch.py --app build/Shaar.app [--new-app OTHER.app] \
  [--case plain|before-unload] [--evidence DIR]
```

- It copies the bundle twice, as the old build 1 and the new build 2. Both copies get a fixture Ed25519 key, generated in pure Python, and `LSEnvironment` `SHAAR_ENGINE_TESTING=1` for the mock keychain. They use the engine-preview identity, the only one that honours `ShaarDataFolderName`, with a unique data folder.
- It serves the signed archive from a loopback appcast. The Info.plist feed stays HTTPS for `UpdateFeed`; the preference domain points Sparkle at the loopback feed. The runner exports the domain first and restores it afterwards. It also removes the identity's `Caches` and `HTTPStorages` folders if the run created them. It refuses to start while a Shaar Engine Preview is running.
- It seeds two loopback tabs and turns on "Warn before quitting".
- It launches the old app with `scripts/sparkle_relaunch_driver.m`, compiled into a dylib and loaded with `DYLD_INSERT_LIBRARIES`. The dylib replaces Sparkle's user driver with a hidden one that chooses Install Update and then Install and Relaunch. `--interface standard` keeps Sparkle's real alerts and presses their buttons in process. The dylib only logs the app's own `terminate:`, runtime quit and engine events.
- Each case requires all of these, with no external kill:
  - the old process exits within 10 s;
  - the clean-shutdown marker is gone and `workspace.json` still holds the seeded tabs;
  - build 2 is installed and launches from the same path;
  - the new process stays running and keeps the tabs.
- The `before-unload` case also clicks the selected page, which has a beforeunload handler.
- On failure it samples the stuck process, then stops only the exact PIDs it printed.

Runs on the mini (December 18, engine 63):

| Build | plain | before-unload |
|---|---|---|
| 0.3.3 production | pass, 0.1–0.2 s | fail: still running after the bound in every run |
| this fix | pass, 0.19 s | pass, 0.08 s |

A Dock-style quit event with no update pending hung the same way on production.

## Where it runs

The hosted shipping stage runs the probe as `sparkle-relaunch`, after `sparkle-update`, on the candidate `build/Shaar.app`. Evidence goes to `build/ci/shipping/sparkle-relaunch/<case>/`. On the mini, put the copy in its own checkout and use the pinned engine archive (`SHAAR_ENGINE_ARCHIVE_PATH`). Bundle it with `bash scripts/bundle-app.sh --with-engine` through `shaar-heavy`, then run the probe on that bundle. Never run it on a laptop: it launches the app and registers bundles with Launch Services, and unregisters them afterwards.

The probe cannot cover these:

- Developer ID signing, notarization and Gatekeeper on the relaunched copy;
- a beforeunload page in a background tab;
- quits that stall in Chromium without a cancellation. The fail-safe covers those, but no case forces one.

Related: [[Quit_Exit_Verification]], [[Session_Durability]], [[Releasing]].
