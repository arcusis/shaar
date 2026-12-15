# Test hygiene

Part of [#3854](https://github.com/arcusis/shaar/issues/3854). Tests that cannot fail or only print cost CI time without protecting behaviour.

Unit stage (`scripts/ci-stage.py`, `test_commands`) runs three Swift passes, each with its own report prefix and coverage profile, merged afterwards:

- `tests` runs with `--no-parallel` and skips the isolated focus test, the serial timing tests and every test whose name contains `Benchmark`. A parallel Swift Testing run hung the 3-core hosted runner until the 30-minute job timeout (merge group run 49544009493, unit and base coverage jobs) while it finished in about 45 seconds on a 16-core Mac; serial costs about 20 seconds more, so the parallel pass was dropped.
- `isolated-focus` runs the SwiftUI first-responder test in its own process.
- `serial-timing` runs `SERIAL_TIMING_TESTS` alone. They compare two wall-clock timings, so other tests must not share the machine. The pass sets `SPEEDUP_BENCHMARK=1`, so the ratio assertions run only there (`BrowserTestEnvironment.assertsSpeedupRatios`). Each pass with an expected case list fails if it did not run exactly those cases once. A new timing-ratio test belongs in that tuple.

Benchmarks only print timings. Run them with `swift test --filter Benchmark`; add `SPEEDUP_BENCHMARK=1` to assert their speedup ratios; every wall-clock ratio assertion sits behind that flag. The sanitizer stage still runs `--no-parallel`.

Render-only tests that write PNGs and assert nothing are gated by `SidebarVisualCaptureSupport.enabled` (`ARCUSIS_SIDEBAR_VISUAL_CI=1` on hosted macOS). They are not in `VISUAL_FILTERS`, so they only run when added there or filtered explicitly; do not read a green unit stage as visual proof.

Source-grep Python tests that duplicate a behavioural Swift test are deleted rather than kept as a second gate. The hidden-document event dispatch patch text pins live in one table, `Tests/ShaarEngineSourceBuildTests/test_hidden_event_dispatch_patches.py`. The SHA-256 of every manifest patch is verified once by `test_manifest_patches_validate_cleanly_with_engine_patches`; per-patch digest copies are not repeated in the table, only manifest listing.

Related: [[CI_Pipeline]], [[CI_Run_Time]], [[Test_Coverage]].
