# Verification harness

Engine probes run in `ShaarVerification`, a separate executable target. The shipped `ArcusisBrowser` executable is a thin `Shaar` target over the `ArcusisBrowser` library and contains no probe code or probe flags.

```sh
bash scripts/bundle-app.sh --with-engine --verification
```

This builds `build/Shaar Verification.app`: the same engine, resources and Info.plist as `build/Shaar.app`, with `ShaarVerification` as its executable and its own bundle identifier, `SHAAR_VERIFICATION_BUNDLE_IDENTIFIER` in `scripts/release-config.sh` (`com.arcusis.browser.verification`). macOS files crash reports, preferences and saved window state by identifier, so a crashing probe never makes the installed Shaar offer to reopen windows. `release_feed.py` rejects a config where the two identifiers match, and `engine_fixture.py` refuses to launch a harness whose Info.plist carries anything but the verification identifier. `bash scripts/test-engine.sh` builds it and passes the probe flags to it; the Source Checks workflow runs the private window fixture the same way.

`ShaarVerification` reaches app internals through `@testable import ArcusisBrowser`, so its release build passes `-Xswiftc -enable-testing` in its own scratch path, `build/swiftpm/verification`. Shipping builds use `build/swiftpm/default`, build only the `ArcusisBrowser` product and never enable testing. `scripts/check-shipping-harness.py`, run by `bundle-app.sh`, reads the verification sources and rejects those symbols, launch flags, and fixture ids in every other `Sources` directory and in the shipping executable. Its source scanner handles nested Swift block comments. The product flag `--render-preview` stays legal. Setting `SHAAR_ENGINE_TESTING` is allowed only in the engine start path.

Test-only engine entry points live in `ChromiumBridgeVerification` (`Sources/ChromiumBridgeVerification`). Only the harness and its tests import it. Each entry point returns nothing unless the runtime started in testing mode with an owned, marked disposable probe root. The trusted-click allowlist `ARCProbeTrustedClickElementAllowed`, `submitTrustedProbeClickInTabID:`, `ARCProbeRootIsOwned`, and `probeFrameworkDevToolsForProfileID:` live there. Smoke and probe launch flags dispatch from `ShaarVerificationMain`.

Shipping verification still requires `com.arcusis.browser`; the bundled Chromium framework and helpers use Shaar identifiers. Identifier separation prevents shared macOS crash/restoration attribution and preferences domains. See [[Quit_Exit_Verification]].

The Source Checks workflow also runs a short normal-window browsing smoke on every pull request and merge-group check. It uses the same hidden verification bundle, performs an unauthenticated Google search, and opens three authored loopback pages. It checks alphabet input through the address launcher and Command-T, captures each authored page for non-black pixels, reopens a closed tab, and audits clean engine shutdown. It makes no visible window or desktop-input claim.

Tests for harness code are in `Tests/ShaarVerificationTests`.

## Space and Profile switch latency

Before the 20 scored same-profile Space switches, the probe selects each target tab once and waits for its native selection and display. It records these two cold-activation warm-up latencies separately as `spaceWarmupSamples`; they are excluded from the steady-state p95 because the first selection of each tab can include one-time WebContents activation and first-display setup. The artifact includes the discarded samples and reason. The baseline-lifecycle engine probe then measures 20 Space switches within one profile and 20 Profile switches between profiles during both initial launch and session restart. The interval starts before the native store selection and ends when the native selection audit confirms the requested tab/profile is active. The budget is p95 <= 100 ms on a local or other non-CI run, and 150 ms where `CI=true`, to allow for a stall of a shared runner. The report fields `latencyBudgetMilliseconds` and `spaceSwitchWithinBudget` keep the 100 ms limit. Each phase also waits for the selected native WebContents to be displayed and checks authored JavaScript snapshots for account, document, and session continuity; those correctness checks are outside the latency interval. Physical paint and energy are not measured.

Related: [[Source_And_Native_Verification]], [[Engine_Interop_Boundary]], [[Build_And_Run]].

## Hidden performance footprint probe

`scripts/measure-footprint.py` launches `build/Shaar Verification.app` with a marked disposable profile and a local-only static HTML fixture. It runs 1, 10 and 30 saved tabs in separate hidden app processes, waits for the selected document by default or every document in eager mode, and records launch-to-ready time, app-plus-descendant RSS, sampled process-tree CPU time, process count, app bundle size and Chromium Framework size. The script never opens the shipping bundle or sends desktop input.

Build the verification bundle once with `nice -n 15 bash scripts/bundle-app.sh --with-engine --verification`, then run `.venv/bin/python scripts/measure-footprint.py --sample-seconds 15`. The result is written to `build/performance-baseline.json`. RSS is summed from `ps` rows for the app and its descendants; physical footprint, energy and physical paint are not measured. The verification app size includes its harness executable and must not be reported as the shipping bundle size.

Run `.venv/bin/python scripts/measure-footprint.py --tab-counts 1000,10000 --spaces 100` to measure lazy startup at both sizes. Each total must divide evenly across 1, 10 or 100 Spaces. The footprint probe uses one profile and opens only the selected page. Eager, sleeping and sleeping-comparison modes load every document and accept up to 100 tabs. For multi-profile restart checks, see [[Saved_Tab_Capacity_Verification]].

Run `swift test --filter WorkspaceScaleTests` for the deterministic 10,000-tab model workload. The serial timing pass enables CPU budgets with `SPEEDUP_BENCHMARK=1`. All runs check projection, compact JSON, search results and page removal.

`--sample-seconds` must be a positive integer; invalid durations are rejected before the verification app is launched.

Run it at least twice: idle CPU over a short window depends on the load of the Mac. See [issue #1058](https://github.com/arcusis/shaar/issues/1058) for the investigation and limits.
