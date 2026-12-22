# Engine source build and patches

Normal bundles, CI and releases fetch the prebuilt archive pinned in `ThirdParty/ChromiumEngine/pin.json`. That file names the engine of production. `scripts/fetch-engine.sh` checks the archive SHA-256 and the extracted framework payload. `scripts/build-chromium-157-source.py` is the opt-in source-build runner; its output is not used by `fetch-engine.sh` or `bundle-app.sh`. Engine archives are published as GitHub releases tagged `engine-157.0.8103.51-shaar.<n>`; the recent ones link their source manifest and list the archive SHA-256.

`ThirdParty/ChromiumEngine/source-build.json` pins Chromium 157.0.8103.51, ungoogled-chromium and ungoogled-chromium-macos source commits, `depot_tools`, the Siso and Git LFS toolchain, the Shaar layer tree digest, the ordered patch list and the required exports. The layer lives in `ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/` and the patches in `ThirdParty/ChromiumEngine/patches/`. See [[Engine_Shaar_Layer_Design]] for the layer design and [[Engine_ABI_Conventions]] for the C ABI.

## Running a source build

```sh
python3 scripts/build-chromium-157-source.py /path/to/fresh/build-root
```

The runner creates fresh Chromium, ungoogled-chromium and ungoogled-chromium-macos checkouts under the build root. It applies the pinned upstream stack, copies the Shaar layer, applies the manifest patch list, records `applied-patches.json`, generates `Release_GN_arm64`, builds `chrome_framework` and the layer unit tests, and runs them with a gtest JSON report. The result (counts, binary SHA-256, exit status) goes to `layer-tests.json` in the build root and into the build receipt under `layerTests`; a failing, timed-out or too-small run (under 84 tests) stops the build after the record is written. See [[Engine_Test_Strategy]]. Options `--prepare-only`, `--resume-after-sync`, `--resume-after-core` and `--resume-after-upstream` stop or resume the stages; `--chromium-reference` accepts a local object reference while checkout files stay fresh. The builder uses `SHAAR_BUILD_WRAPPER` when set, otherwise `autoninja`.

Facts that matter when running it:

- Run source builds on a dedicated release or build Mac, not on a development machine. The manifest sets 4 sync jobs and 8 build jobs, and records a 100 GiB free-space floor; the runner itself refuses to start with less than 25 GiB free.
- Sync is shallow: the Chromium clone uses `--depth 1` and `gclient sync --no-history`.
- The generated `args.gn` sets `shaar_enable_probe_exports = true`, so CI probe symbols such as `_shaar_tab_get_probe_state` are exported. The runner does not set `concurrent_links`; an earlier value of 1 conflicted with `use_thin_lto = true` (#3767).
- Chromium 157 replaced `BrowserList` with `GlobalBrowserCollection` (`chrome/browser/ui/browser_window/public/global_browser_collection.h`). The layer observes it through `BrowserCollectionObserver`.
- Verify a patched tree with `python3 scripts/engine_patches.py --verify-tree <src>` (add `--builder-receipt <root>/applied-patches.json` for a tree built by the runner). Apply the series to a clean checkout with `bash scripts/engine-apply-patches.sh <src>`. The receipt is embedded in the engine archive; fetch and bundle verification reject a missing or incomplete patch series. It records the patch inputs and application run. It does not attest the compiled binary's source provenance.

Test the runner and the engine tooling with the Python suites under `Tests/ShaarEngineSourceBuildTests`, `Tests/EnginePatchTests`, `Tests/EnginePayloadTests`, `Tests/EngineBundleTests` and `Tests/FetchEngineTests`; `scripts/test-python.py` discovers them. Passing tests does not prove runtime behavior, signing or release readiness.

## Layer unit tests in the ungoogled tree

`ninja shaar_layer_unittests` stops before linking. Its test-support dependencies pull in Chromium's WebUI test TypeScript for settings, history and extensions, which does not compile against ungoogled-chromium's changes: removed Safe Browsing settings and search-engine fields, about 280 type errors. The layer tests never use that test data.

Engines 63 to 69 ran the tests as follows:

1. Built every link input with `ninja -k 0`.
2. Compiled the remaining objects with the commands from `ninja -n -v`.
3. Gave the two WebUI test-data objects stand-in `webui_test_resources` grit files in the out directory.
4. Ran the archive and link edges by hand, rebuilding their response files from `ninja -t compdb -x`.

Result: 323 of 327 tests passed on engine 63, 325 of 329 on engine 64 and 328 of 332 on engine 65, 357 of 361 on engine 66, 365 of 369 on engine 67, 378 of 382 on engine 68 and 395 of 399 on engine 69. The 4 failures are keychain tests that expect the `Shaar Safe Storage` identity. Only the packed framework carries that name, because `rebrand-engine-framework.py` sets it; the raw test binary still reports `Chromium Safe Storage`.

`shaar_history_unittests` and `shaar_site_data_unittests` can also be linked and run on their own: they use the test main of the layer tests. Through ninja they stop at the same WebUI test data, and they would link the framework first. Once the layer tests have been built, compile the changed objects with their own commands (`ninja -t commands -s <object>`) and link as in step 4. Most of the other small targets name no test main, so they probably do not link.

## Hardening notes

- The DevTools frontend overlay staging script rejects symlinked source files, so staging cannot copy content from outside the pinned overlay.
- The ABI contract checker requires source-build patch paths to stay inside the repository before reading their pinned contents. Symlink loops in those paths are reported as invalid repository paths.
- The ABI contract checker also requires the pinned framework to contain each event payload kind in `REQUIRED_EVENT_KINDS` (today `capture_changed`). Symbol and header checks pass for an engine built without the code that sends such an event. Engine shaar.32 was one: it never sent `capture_changed`, so the capture indicator never appeared and every media probe failed with "Capture indicator did not reach expected state true" (#1769). The archive's patch receipt does not cover the layer, so it cannot catch this. The check only proves the kind is a whole C string in the framework binary, so it catches an engine built without the sender but not one whose sender never runs; the engine fixtures' media probe covers that.
- The engine payload CLI reports non-UTF-8 pin files as malformed through its machine-readable failure report. The payload verifier also rejects symlink cycles.
- The test-engine fetcher and the pinned engine fetcher refuse symlinked cache and `.partial` archive paths before invoking `gh` or `curl`.

## Downloads directory

The layer's downloads module (`shaar_downloads.cc`) gets and sets the download directory of one loaded regular profile through Chromium's `DownloadPrefs`. It rejects private and policy-controlled profiles and directories that are not absolute, existing and writable, and it turns off Chromium's save-location prompt so the chosen directory is used directly. See [[Download_Library]]. Compilation and runner tests do not prove per-profile runtime download isolation, restart persistence, UI behavior, signing or release readiness.

## Keychain and signing

Local ad-hoc `bundle-app.sh` builds have no Team ID, so macOS prompts for `Shaar Safe Storage` Keychain access on every rebuild. Release builds signed with Developer ID (`scripts/release.sh --notarize --upload`) bind `Shaar Safe Storage` to the Shaar team identifier and the `com.arcusis.browser` application identifier; see [[Releasing]].

Related: [[Engine_MAS_Build]], [[Build_And_Run]], [[Engine_Interop_Boundary]], [[Download_Library]], [[Releasing]], [[Quit_Exit_Verification]].
