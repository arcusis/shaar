# Adding a Shaar DevTools panel

Each Shaar DevTools panel occupies one TypeScript and Lit directory.

`ThirdParty/ChromiumEngine/devtools-frontend/front_end/panels/shaar/<feature>/`

Copy `build-info/` (the proof panel, titled Shaar). The panel subclasses `UI.Panel.Panel`, calls `super(id, true)`, and renders with `html` / `render` from `ui/lit/lit.js` in `performUpdate`. UI strings use `i18n.i18n.registerUIStrings` and the path from `front_end`, for example `panels/shaar/<feature>/<feature>-meta.ts`.

Registration is one import in `front_end/panels/shaar/shaar-meta.ts`:

`import './<feature>/<feature>-meta.js';`

Add the matching `"<feature>:meta"` dep and the matching `"<feature>:unittests"` dep in `front_end/panels/shaar/BUILD.gn`, in the same order. That directory's `BUILD.gn` is the shared file beside the import. Do not add another import to `devtools_app.ts`, and do not add a per-feature Chromium patch. Patch `0065` already imports `shaar-meta.js`, depends on `../../panels/shaar:meta`, lists `panels/shaar:unittests` once, and makes `models/persistence:bundle` visible to `panels/shaar/*` for Workspace folders.

The engine patches for this overlay are `0064-shaar-devtools-theme-157.patch` and `0065-shaar-devtools-frontend-registration.patch`. `0066-shaar-devtools-hydration-panel.patch` is not part of this layout. Keep `"..:*"` on the feature meta visibility. The shared entrypoint typechecks through `meta_typescript_checked`, so `../:meta` alone is not visible.

`Tests/ShaarEngineSourceBuildTests/test_devtools_frontend_157.py` reads the feature list from those `shaar-meta.ts` imports in `test_each_feature_has_one_registration_line`. A feature pull request adds the directory, the one import, and the two `BUILD.gn` deps, in that order. Leave that test's expected list alone.

`scripts/stage-shaar-devtools-frontend.py` hardlinks the `shaar` directory into `front_end/panels/shaar`. In a Chromium tree the destination is `third_party/devtools-frontend/src/front_end/panels/shaar`. `devtools_entrypoint` generates the GRD. Chromium 157 uses `0064-shaar-devtools-theme-157.patch` for the palette and the host-config hides. Panel CSS stays in the feature.

Directories: `build-info` (#1469), `viewports` (#1481), `network-rules` (#1482), `copy-for-agent` (#1483), `hydration-diff` (#1484), `graphql-trpc` (#1485), `stacking` (#1486), `overflow` (#1487), `focus-contrast` (#1488), `server-log` (#1594).

A standalone `devtools-frontend` checkout (`$DEVTOOLS_FRONTEND`) pinned to `12ada949de6a27116dea47c600da5322f44c64f4` is enough to build and unit-test a panel without a Chromium build. Run the build and tests with `depot_tools` on `PATH`, `DEPOT_TOOLS_UPDATE=0` and `NINJA_CORE_LIMIT=4`: `npm run build`, then `npm test -- front_end/<suite>`. Do not set `DEPOT_TOOLS_BOOTSTRAP_PYTHON3=0`.

That selects vpython's Python 3.8, and current `autoninja` needs Python 3.11. `npm test` without a `front_end/` path also runs end-to-end tests. On that checkout `0065-shaar-devtools-frontend-registration.patch` applies with `git apply -p4`. `0064` also edits Chromium browser files, so it stays on the Chromium tree. Upstream `SettingRegistration.test.ts` passed 8 tests. After staging, `front_end/panels/shaar/build-info/BuildInfoPanel.test.ts` passed 1 test.

## Application responsibilities

The overlay owns the Developer Tools interface. The app keeps only the F12 and Option-Command-I routes to the docked Developer Tools and its own [[Shaar_Inspector]]. Do not restore the retired SwiftUI panels, their settings or their saved layout. Engine behavior stays in the engine patches: the app does not recreate web APIs with injected page scripts or signals a page can see. Keep hidden checks in `ShaarVerification`, outside the shipped target; the F12 route check must show that the dock opens while every window stays hidden.

The engine also exposes idle override and touch emulation directly to the app. Heap snapshots have a 64 MB limit (historical patches `0039` to `0044`).
