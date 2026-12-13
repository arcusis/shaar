# Renderer recovery

Renderer termination shows a native recovery panel while retaining the live tab, space, and profile. Reload page, the toolbar, and Command-R use the selected owning profile; stale controls cannot reload another tab or a replacement document. A committed replacement document clears the panel. Failed-page find state and pending consent are canceled. Background failures preserve the current selection and launcher. Failure metadata is transient; relaunch opens the saved page URL normally. Recovery can lose unsaved forms and JavaScript state. The strict abrupt-process probe described below currently fails for cookies that have not reached disk.

Renderer recovery checks intentionally terminate an authored localhost renderer through in-process CDP, with no debugging socket. The crash hook is restricted to disposable probe runs and dedicated loopback fixture paths. Checks verify real termination callbacks, retained tab identity/profile, reload into a fresh document with the same cookies/local storage, resumed Find, stale/foreign/background reload rejection, and preservation of unrelated live account documents and launcher state. A failed background tab is left for graceful browser restart to verify normal restoration from its saved URL. Native recovery light/dark layouts are captured offscreen. Unit checks cover consent cancellation, stopped/rejected reloads, and exclusion of failure state from session persistence. These checks do not establish recovery from browser-process crashes, physical memory pressure, every extension renderer, or actual native input.

Related: [[Abrupt_Restart_Durability]], [[Verification_Harness]], [[Source_And_Native_Verification]].

## Crash report triage

Use this method when a crash sweep is needed. It condenses a sweep run in November 2026 on Chromium 157.0.8103.51.

- Collect `.ips`, `.crash`, `.hang` and `.spin` files from `~/Library/Logs/DiagnosticReports`, including its `Retired` folder, and from the artifacts of recent CI runs. Group reports by faulting frame and engine version.
- Symbolicate only with a dSYM whose UUID matches the report. Reports from other framework or app builds carry other UUIDs. A mismatched dSYM gives best-effort names, and its offsets must not be promoted to source lines.
- Record each cluster with its count, first and last time, engine version and disposition. Treat a report from an old engine pin as outside the current source target until its exact symbols are available.
- Verification-harness crashes (for example an uncaught `NSJSONSerialization` exception in a probe) are probe bugs, not product crashes. Fix them in the probe.

Fixes that came out of that sweep: a helper started with a wrong framework path (#1601), `RefreshDownloads` called before profile history was ready (#1619), and use-after-free in `shaar_profile_delete` and `shaar_profile_set_https_only` during profile deletion (profile handles are now retained and observed during deletion, and cleared at engine stop, #3749). Quit during a pending navigation is covered in [[Quit_Exit_Verification]].
