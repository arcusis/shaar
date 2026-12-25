# Renderer recovery

Renderer termination shows a native recovery panel while retaining the live tab, space, and profile. Reload page, the toolbar, and Command-R use the selected owning profile; stale controls cannot reload another tab or a replacement document. A committed replacement document clears the panel. Failed-page find state and pending consent are canceled. Background failures preserve the current selection and launcher. Failure metadata is transient; relaunch opens the saved page URL normally. Recovery can lose unsaved forms and JavaScript state.

Renderer recovery checks intentionally terminate an authored localhost renderer through in-process CDP, with no debugging socket. The crash hook is restricted to disposable probe runs and dedicated loopback fixture paths. Checks verify real termination callbacks, retained tab identity/profile, reload into a fresh document with the same cookies/local storage, resumed Find, stale/foreign/background reload rejection, and preservation of unrelated live account documents and launcher state. A failed background tab is left for graceful browser restart to verify normal restoration from its saved URL. Native recovery light/dark layouts are captured offscreen. Unit checks cover consent cancellation, stopped/rejected reloads, and exclusion of failure state from session persistence. These checks do not establish recovery from browser-process crashes, physical memory pressure, every extension renderer, or actual native input.

Related: [[Abrupt_Restart_Durability]], [[Verification_Harness]], [[Source_And_Native_Verification]].

## Crash report triage

- Collect `.ips`, `.crash`, `.hang` and `.spin` files from `~/Library/Logs/DiagnosticReports`, including its `Retired` folder, and from the artifacts of recent CI runs. Group them by faulting frame and engine version.
- Symbolicate only with a dSYM whose UUID matches the report. A mismatched dSYM gives best-effort names, and its offsets are not source lines.
- Record each group with its count, first and last time, engine version and decision. A report of an old engine pin is not evidence about the current one until its exact symbols are available.
- A crash of a probe, such as an uncaught `NSJSONSerialization` exception, is a probe bug. Fix it in the probe.
