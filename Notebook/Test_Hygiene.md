# Test hygiene

Part of [#3854](https://github.com/arcusis/shaar/issues/3854). Tests that cannot fail or only print cost CI time without protecting behaviour.

Unit stage (`scripts/ci-stage.py`, `test_commands`) runs three Swift passes, each with its own report prefix and coverage profile, merged afterwards:

- `tests` runs Swift Testing in parallel (XCTest stays sequential) and skips the isolated focus test, the serial timing tests and every test whose name contains `Benchmark`.
- `isolated-focus` runs the SwiftUI first-responder test in its own process, and the commit hook does the same. All windows of a process share one text field editor, and `WindowTextFieldFocusAnchor` takes the keyboard back only in the key window. The window in this test is never key, so next to `TextFieldFocusHandoffTests` it failed every time, with 40 turns of waiting and with 400 ([#4115](https://github.com/arcusis/shaar/issues/4115)).
- `serial-timing` runs `SERIAL_TIMING_TESTS` alone. They assert a time or compare two, so other tests must not share the machine: `workspaceFavoritePageValidationScalesWithSpaces` normally measures a ratio of 6 to 11, and reached 24.8 against its limit of 24 next to the whole suite (merge queue run 50960232574). The commit hook also leaves these tests out of its main run and runs them one by one afterwards, together with the focus test. The pass in CI sets `SPEEDUP_BENCHMARK=1`, so the assertions behind `BrowserTestEnvironment.assertsSpeedupRatios` run only there; the two workspace ratios and the ten second limit of the bookmark scanner are asserted in the hook too. Each pass with an expected case list fails if it did not run exactly those cases once. A new test that asserts a time belongs in that tuple (`scripts/ci_support.py`).

Benchmarks only print timings. Run them with `swift test --filter Benchmark`; add `SPEEDUP_BENCHMARK=1` to assert their speedup ratios; their ratio assertions sit behind that flag. The sanitizer stage still runs `--no-parallel`.

Render-only tests that write PNGs and assert nothing are gated by `SidebarVisualCaptureSupport.enabled` (`ARCUSIS_SIDEBAR_VISUAL_CI=1` on hosted macOS). They are not in `VISUAL_FILTERS`, so they only run when added there or filtered explicitly; do not read a green unit stage as visual proof.

Source-grep Python tests that duplicate a behavioural Swift test are deleted rather than kept as a second gate. The hidden-document event dispatch patch text pins live in one table, `Tests/ShaarEngineSourceBuildTests/test_hidden_event_dispatch_patches.py`. The SHA-256 of every manifest patch is verified once by `test_manifest_patches_validate_cleanly_with_engine_patches`, and `Tests/EnginePatchTests/test_patch_manifests.py` checks that every patch file is listed exactly once across the manifests. Per-patch tests do not repeat either check; they keep only application-order and patch-content assertions. Layer file digests are checked as a whole by `test_manifest_lists_every_layer_file_with_its_digest` in `test_external_app_consent_patch.py`; several per-patch tests still repeat digests for their own layer files.

## Parallel deadlock on three-core runners

The first parallel pass (#3870) hung both merge group unit jobs of run 49544009493 until the 30-minute timeout, so it shipped serial. A hosted probe of that merge group head reproduced the hang, and a thread sample showed the cause:

- Swift's cooperative thread pool has one thread per CPU, three on a hosted runner.
- Three nonisolated Swift engine ABI tests each blocked a pool thread in `DispatchQueue.main.sync` (`shaarOnMainThreadSynchronously`), waiting for the main thread.
- The main thread was running a `@MainActor` capture test that called Vision text recognition synchronously. `VNRecognizeTextRequest` blocks its caller until work it schedules on the cooperative pool finishes, and no pool thread was free.

On a 16-core Mac a free pool thread always remained, so the run passed locally. A standalone check confirms the mechanism: with every pool thread blocked for 20 seconds, a main-thread text request waits those 20 seconds and then fails. #3879 deleted the ABI client and its `main.sync`, which removed one side of the cycle. `VisualTextRecognition` now runs requests one at a time on its own queue and its callers `await` them, so OCR never holds the main thread while it needs the pool. Every test OCR goes through it: PNG captures through `lines(in:)` or `observations(in:)`, in-memory bitmaps through `literalLines(in:)` (no upscaling, no language correction, so a clipped word stays clipped). Hosted probes of the parallel unit stage passed six runs out of six (three before and three after this change); Swift Testing took 55 to 83 seconds there against 131 seconds serial.

Rules for tests in the parallel pass: never block the main actor on work that needs the cooperative pool (synchronous Vision, semaphores waiting for a `Task`), and never block a pool thread waiting for the main thread or another task (`DispatchQueue.main.sync`, semaphores signalled by a `Task`). Await a signal instead, as `BrowserImportCancellationTests` does, and finish the stream when the producer ends so a missing signal fails instead of hanging. A test that must wait on semaphores runs that part on its own thread and awaits the result, as `SnapshotFileTests.separateSnapshotValuesSerializeWritesToTheSamePath` does.

Every Swift test run in CI stops after five minutes without output (`SWIFT_TEST_STALL_SECONDS`; a healthy hosted run is silent for about a minute at most). Before stopping, it samples the threads of each test process into `swift-test-stall-<pid>.txt` in the stage's evidence, so a new deadlock fails in minutes with its stacks instead of at the job timeout. A failed sample is logged as a warning and the run still ends with status 124. The watched command leads its own process group, so `ci-stage.py` stops that group when it is interrupted or gets SIGTERM.

## Waiting for the main actor

Swift Testing starts every test at once by default. About 1900 of the 2800 tests need the main actor, so they stood in one queue, and a test that suspends goes back to its end. In runs 50940020374 and 50941935446 most of them ended only after 50 to 60 seconds, and tests with a one-minute limit failed although they need milliseconds ([#4115](https://github.com/arcusis/shaar/issues/4115)).

- `PARALLEL_SWIFT_TESTS` in `scripts/ci_support.py` sets how many test cases run at the same time, for the `tests` pass and the commit hook. A test case waits for a place first; its `.timeLimit` starts when it has one. Swift Testing reads the value from `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`, which exists in Swift 6.3 and 6.4. The name says experimental: if a new toolchain drops it, all tests start at once again and this problem returns.
- The times printed per test still include the wait for a place, because Swift Testing reports a test as started before it has one.
- Do not repeat a durable save in a loop in a `@MainActor` test. Each `DurableFileWriter.replace` with a backup flushes to the disk three times; one test with 600 saves held the main actor for 8 to 10 seconds. Write the starting file directly and save once.
- Wait for the event, not for a number of turns or a time. `TextFieldFocusHandoffTests` looks again each time the first responder of its window changes.
- Everywhere else use `eventually { condition }` from `Tests/TestSupport/Eventually.swift`. It looks every 10 milliseconds and gives up after 30 seconds, but not before 100 looks, so a slow machine only makes the test longer. All app tests wait for the same main actor: on a busy Mac a test got three looks in 34 seconds. `testObserverPublishesInsetsAfterJoiningAWindow` gave the run loop 0.1 seconds, and on a busy runner nothing ran in that time (merge queue run 50975511805). `closingCancelsThePendingDeveloperDrainCall` waited for 100 turns of the main actor (`for _ in 0..<100 where … { await Task.yield() }`). The end of a cancelled call comes from another thread, so the turns can be over before it arrives (merge queue run 51199463944).
- Keep a fixed wait only before a check that something has *not* happened, or where the time itself is part of the test, like the hold of a dragged tab.

Related: [[CI_Pipeline]], [[CI_Run_Time]], [[Test_Coverage]], [[Coverage_Determinism]].
