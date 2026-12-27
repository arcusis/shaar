# Test hygiene

Require assertions that fail when the behavior under test regresses. Logging alone provides no regression protection.

Unit stage (`scripts/ci-stage.py`, `test_commands`) runs three Swift passes, each with its own report prefix and coverage profile, merged afterwards:

- `tests` runs Swift Testing in parallel (XCTest stays sequential) and skips the isolated focus test, the serial timing tests and every test whose name contains `Benchmark`.
- `isolated-focus` runs the SwiftUI first-responder test in its own process, and the commit hook does the same. All windows of a process share one text field editor, and `WindowTextFieldFocusAnchor` takes the keyboard back only in the key window. The window in this test is never key, so next to `TextFieldFocusHandoffTests` it cannot pass. Its suite now also takes the turn for the keyboard (`.keyboardTurn`), for a plain `swift test` that has no such process. A turn helps only against suites that take one, and many others open a text field too. So a test that waits between two looks asks its `FieldKeyboardWindow` which field got the keyboard, and not who has it later.
- `serial-timing` runs `SERIAL_TIMING_TESTS` alone. They assert a time or compare two, so other tests must not share the machine: `workspaceFavoritePageValidationScalesWithSpaces` is one of them. The commit hook also leaves these tests out of its main run and runs them one by one afterwards, together with the focus test. The pass in CI sets `SPEEDUP_BENCHMARK=1`, so the assertions behind `BrowserTestEnvironment.assertsSpeedupRatios` run only there; the two workspace ratios and the ten second limit of the bookmark scanner are asserted in the hook too. Each pass with an expected case list fails if it did not run exactly those cases once. A new test that asserts a time belongs in that tuple (`scripts/ci_support.py`).

Benchmarks only print timings. Run them with `swift test --filter Benchmark`; add `SPEEDUP_BENCHMARK=1` to assert their speedup ratios; their ratio assertions sit behind that flag. The sanitizer stage still runs `--no-parallel`.

Render-only tests that write PNGs and assert nothing are gated by `SidebarVisualCaptureSupport.enabled` (`ARCUSIS_SIDEBAR_VISUAL_CI=1` on hosted macOS). They are not in `VISUAL_FILTERS`, so they only run when added there or filtered explicitly; do not read a green unit stage as visual proof.

No test may make a sound on a developer's Mac: it opens the sound output, and wireless headphones then leave the phone or computer they play from. Suites that play real media carry `.playsMedia` (`MediaTestTrait.swift`). They run in the `unit` and sanitizer stages of CI, where GitHub sets `GITHUB_ACTIONS=true`, and are skipped elsewhere; `SHAAR_MEDIA_TESTS=1` runs them by hand. macOS also beeps for a key that nobody takes, so a test does not send one through `NSApplication`; `SiteControlsButtonTests` asks the listener of the app instead.

A Swift test that needs settings of its own takes them from `TemporaryDefaults` and calls `remove()` at the end, or uses the short form `withTemporaryDefaults` (`Tests/TestSupport/TemporaryDefaults.swift`). With an ordinary suite name every run leaves a file of 42 bytes in the Preferences folder of the Mac: macOS writes it some seconds after `removePersistentDomain`, also when the test has deleted the file. The helper uses a path in a temporary folder as the name.

Source-grep Python tests that duplicate a behavioural Swift test are deleted rather than kept as a second gate. The hidden-document event dispatch patch text pins live in one table, `Tests/ShaarEngineSourceBuildTests/test_hidden_event_dispatch_patches.py`. The SHA-256 of every manifest patch is verified once by `test_manifest_patches_validate_cleanly_with_engine_patches`, and `Tests/EnginePatchTests/test_patch_manifests.py` checks that every patch file is listed exactly once across the manifests.

Per-patch tests do not repeat either check; they keep only application-order and patch-content assertions. Layer file digests are checked as a whole by `test_manifest_lists_every_layer_file_with_its_digest` in `test_external_app_consent_patch.py`; several per-patch tests still repeat digests for their own layer files.

## Parallel tests on runners with few cores

Swift's cooperative thread pool has one thread per CPU, three on a hosted runner, so a test that blocks a pool thread can deadlock the whole pass. `VisualTextRecognition` runs text recognition one request at a time on its own queue and its callers `await` it, because Vision blocks its caller until work on that pool finishes. Every test OCR goes through it: PNG captures through `lines(in:)` or `observations(in:)`, in-memory bitmaps through `literalLines(in:)` (no upscaling and no language correction, so a clipped word stays clipped).

Rules for tests in the parallel pass: never block the main actor on work that needs the cooperative pool (synchronous Vision, semaphores waiting for a `Task`), and never block a pool thread waiting for the main thread or another task (`DispatchQueue.main.sync`, semaphores signalled by a `Task`).

Await a signal instead, as `BrowserImportCancellationTests` does, and finish the stream when the producer ends so a missing signal fails instead of hanging. A test that must wait on semaphores runs that part on its own thread and awaits the result, as `SnapshotFileTests.separateSnapshotValuesSerializeWritesToTheSamePath` does.

Every Swift test run in CI stops after five minutes without output (`SWIFT_TEST_STALL_SECONDS`; a healthy hosted run is silent for about a minute at most). `NSUnbufferedIO` makes the test process print each line at once. Without it the lines wait for a full block of 64 KiB, and a sanitizer run can be stopped while its tests still run.

Before stopping, the run samples the threads of each test process into `swift-test-stall-<pid>.txt` in the stage's evidence, so a new deadlock fails in minutes with its stacks instead of at the job timeout. A failed sample is logged as a warning and the run still ends with status 124. The watched command leads its own process group, but `swift test` gives each test process another one. So `ci-stage.py` samples and stops what the command started, by parent and not by group, also when it is interrupted or gets SIGTERM.

## Waiting for the main actor

Swift Testing starts every test at once by default. Most tests need the main actor, so they would stand in one queue, and tests with a time limit would fail although they need milliseconds.

- `PARALLEL_SWIFT_TESTS` in `scripts/ci_support.py` sets how many test cases run at the same time, for the `tests` pass and the commit hook. A test case waits for a place first; its `.timeLimit` starts when it has one. Swift Testing reads the value from `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`, which exists in Swift 6.3 and 6.4. The name says experimental: if a new toolchain drops it, all tests start at once again and this problem returns.
- The times printed per test still include the wait for a place, because Swift Testing reports a test as started before it has one.
- Do not repeat a durable save in a loop in a `@MainActor` test. Each `DurableFileWriter.replace` with a backup flushes to the disk three times. Write the starting file directly and save once.
- Wait for the event, not for a number of turns or a time. `TextFieldFocusHandoffTests` looks again each time the first responder of its window changes.
- Everywhere else use `eventually { condition }` from `Tests/TestSupport/Eventually.swift`. It looks every 10 milliseconds and gives up after 30 seconds, but not before 100 looks, so a slow machine only makes the test longer. All app tests wait for the same main actor, so on a busy Mac one look can take seconds. Do not give the run loop a fixed short time, and do not count turns of the main actor: the end of a cancelled call comes from another thread and can arrive later.
- Keep a fixed wait only before a check that something has *not* happened, or where the time itself is part of the test, like the hold of a dragged tab.

Related: [[CI_Pipeline]], [[Test_Coverage]], [[Coverage_Determinism]].
