# Saved-tab capacity verification

Run the native saved-tab fixture with `bash scripts/test-engine.sh --saved-tab-capacity`. This builds the [[Verification_Harness]] bundle. The runner creates fresh marked temporary profiles and executes initial/restart phases against loopback HTTP fixtures. It does not use external accounts or existing browser data.

The default managed fixture contains 12 Spaces with 120 pinned/ordinary tabs each (1,440 saved tabs), four profile UUIDs deliberately shared across three Spaces each, nested folders, collapse state and stable selections. It starts one selected native document and visits eight Spaces. Every visited tab keeps its original Chromium tab ID, native view, window owner and authored document instance; every unvisited ID has no native view or owner. Native live count stays at most eight throughout visits, revisits and final selection restoration.

For larger runs, use `bash scripts/test-engine.sh --saved-tab-capacity 10000` for 100 Spaces across ten profiles or `bash scripts/test-engine.sh --saved-tab-capacity 1000` for ten Spaces across five profiles. Both use 100 tabs per Space, ten pins in three nested folders and five pinned Split Views per Space. Each phase starts with one live document and visits two Spaces per profile, for a maximum of 20 or ten live documents respectively. The selected tab is outside a split. Keep Alive is disabled and every URL points to the authored loopback fixture. Both phases must match the requested size and the same run ID.

Persistent authored cookies and localStorage markers differ across profiles and match across deliberately shared-profile Spaces. Distinct per-tab sessionStorage markers remain unchanged on each revisit. This does not promise cross-restart sessionStorage durability. Managed metadata, including IDs, URLs/titles, pins, folders and selections, is compared exactly before restart engine attachment. Shutdown checks the owned window, engine and runtime-router cleanup.

Reports bind mode, phase, run identity, counts and cleanup. Capacity-only evidence cannot satisfy the full account/MV3 baseline. Timings are observations, not latency thresholds or total-process memory measurements. This fixture verifies many saved tabs with bounded live documents; hundreds of simultaneous live renderers, physical interaction and external service workflows remain separate acceptance gates.

A saved tab has no engine page until it is used. After launch only the selected page, the other panes of its Split View and tabs with Keep Alive are opened. `BrowserEngine.reconcile` runs after every change and asks the engine only about tabs that are open, about to open, or held by another window (`BrowserRuntimeRouter.tabIDs(outsideWindow:)`).

`BrowserEngineManyTabsTests` counts these questions with 3,000 saved tabs. An unopened tab costs its saved record, about 400 bytes in the file, and its share of the walks over all tabs: 0.7 ms for one reconcile and 2.8 ms for the sleep check every 30 seconds, for all 3,000 tabs. The engine still loads every profile that has a Space at launch.

Related: [[Profile_Space_Isolation]], [[Managed_Workspace_Persistence]], [[Source_And_Native_Verification]].
