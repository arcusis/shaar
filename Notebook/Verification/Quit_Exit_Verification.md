# Quit exit verification

Successful shutdown terminates the browser process and every Chromium helper. Two engine behaviors could leave a windowless process running:

- Chromium background mode. Extensions with the `background` permission may keep Chromium alive after its windows close. Chromium has no switch for it, so the runtime sets `background_mode.enabled` to false in the profile directory's `Local State` before every launch. An unreadable `Local State` is left for Chromium to recover.
- A lost event-loop stop. After every browser closes, Chromium releases its keep-alives and stops the AppKit loop when idle. If that stop is lost, the process stays in `-[NSApplication run]`. The runner's exit bound and the process-group check detect this.

The host's quit fail-safe is separate. `-[ARCShaarRuntime quit]` arms an `_exit(0)` timer in non-test builds, 3.5 s and longer while pages are still asked. The timer captures a quit generation, so a quit cancelled and repeated within 3.5 s cannot be killed by the first attempt's timer. It does nothing while a page's beforeunload prompt waits for an answer, and Leave arms it again; see [[BeforeUnload_Quit]].

```sh
bash scripts/test-engine.sh --quit-exit
```

The probe loads the MV3 fixture into two disposable profiles, restores hidden host windows, then sends the host's Quit menu action. The runner times the browser exit (15 s bound) and the absence of its process group (10 s bound) from the probe's checkpoint and writes `<phase>-quit-exit.json`. `<phase>-quit-keepalive.log` samples Chromium's keep-alive registry until the loop ends.

The post-loop audit reloads `workspace.json` after draining pending writes and compares every window ID and session with the snapshot before Quit. An exit with no windows, missing tabs, a changed selection or new closed-tab records fails. This covers the host's menu route, not a physical Command-Q or an external kill.

The bridge publishes a confirmed window close synchronously, before the engine loop can return. Native teardown stays queued until the close callback unwinds.

One helper is meant to outlive the browser. At quit the engine starts `--type=code-sign-clone-cleanup`, which waits for the browser to exit and then deletes the engine's temporary copy of the app. Until patch `0197` it also set up a data folder it never uses: the default one, because it is started without `--user-data-dir`.

That left an empty `Chromium` folder in Application Support and stopped the helper with a crash report when the folder could not be created (#3953). Patch `0197` skips that step for this helper only. Its crash handler, logging and feature start-up do not need the folder. The App Store series applies on top of `0197` and changes the same file, so the added include stands apart from the lines `0179` expects.

`BackgroundModeLocalStateTests` and `QuitExitRunnerTests` cover the preference and the runner's exit accounting. CI repeats the probe at least three times.

Related: [[Verification_Harness]], [[Session_Durability]], [[Engine_Source_Build]], [[Managed_Host_Verification]], [[Source_And_Native_Verification]].
