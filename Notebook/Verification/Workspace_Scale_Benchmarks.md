# Workspace scale benchmarks

Measure saved state and live Chromium documents separately. The two 10,000-tab fixtures exercise different costs.

| Fixture | Workload | Evidence |
| --- | --- | --- |
| [WorkspaceScaleTests](../../Tests/BrowserCoreTests/WorkspaceScaleTests.swift) | 100 Spaces, ten Profiles, 50 Keep Alive tabs and 200 localhost tabs | Project pinned splits into a second window, validate identities, propagate pin changes, round-trip compact JSON and remove development pages. Search includes 5,000 bookmarks and 25,000 history entries. |
| [[Saved_Tab_Capacity_Verification]] | 100 Spaces across ten Profiles with Keep Alive disabled | Visit two Spaces per Profile. At most 20 documents are live per phase. Compare metadata, storage isolation and cleanup across restart. |

Source tests measure synchronous thread CPU time. Only the serial timing pass enforces debug budgets. Native capacity runs report observations for an authored loopback workload. Neither fixture establishes interactive frame pacing or support for 10,000 simultaneous renderers.

Record the revision, machine, power state, test mode, saved count and peak live count with each result. See [[Hardware_Adaptive_Performance]] and [[Verification_Harness]].
