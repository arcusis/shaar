# Shaar DevTools frontend overlay

Shaar-owned DevTools panels live here and compile into the Chromium DevTools
frontend. Each feature is TypeScript and Lit, in its own directory:

`front_end/panels/shaar/<feature>/`

The shared registration file is `front_end/panels/shaar/shaar-meta.ts`. A
feature adds one import line there, the matching `"<feature>:meta"` dep, and
the matching `"<feature>:unittests"` dep in `front_end/panels/shaar/BUILD.gn`.
The Chromium registration patch imports that one shared file and lists
`panels/shaar:unittests` once. Do not add another import to `devtools_app.ts`.

`scripts/stage-shaar-devtools-frontend.py` hardlinks this directory to
`front_end/panels/shaar` before `gn`. In a Chromium tree that destination is
`third_party/devtools-frontend/src/front_end/panels/shaar`. The frontend's
`devtools_entrypoint` target generates the GRD.

To run the frontend unit tests, use a standalone `devtools-frontend` checkout
pinned to `40da9a2f224cd64c35cc55d804891e70885339ba` (referred to below as
`<devtools-frontend-checkout>`). Put `depot_tools` on `PATH` and set
`DEPOT_TOOLS_UPDATE=0` and `NINJA_CORE_LIMIT=4`. Do not set
`DEPOT_TOOLS_BOOTSTRAP_PYTHON3=0`. That selects vpython's Python 3.8, and
current `autoninja` needs Python 3.11, so point
`depot_tools/python3_bin_reldir.txt` (gitignored) at a Python 3.11 or newer
install. `npm test` also runs end-to-end tests unless the path is
`front_end/<suite>`. Upstream
`front_end/core/common/SettingRegistration.test.ts` passes 8 tests on this
checkout. After staging,
`front_end/panels/shaar/build-info/BuildInfoPanel.test.ts` passes 1 test.
Its `front_end/` directory is the standalone layout, so the registration patch
applies there with `git apply -p4`.

## Add a feature

1. Copy `build-info/` to `front_end/panels/shaar/<feature>/`. Keep `"..:*"` on the feature meta visibility. The shared entrypoint typechecks through `meta_typescript_checked`, so `../:meta` alone is not visible.
2. Add one line to `shaar-meta.ts`: `import './<feature>/<feature>-meta.js';`
3. Add `"<feature>:meta"` to the `ts_deps` list in `BUILD.gn` beside that file.
4. Add `"<feature>:unittests"` to the `unittests` group in that same file.

Panel directories:

| Directory | Issue |
| --- | --- |
| `build-info` | #1469 proof panel |
| `viewports` | #1481 |
| `network-rules` | #1482 |
| `copy-for-agent` | #1483 |
| `hydration-diff` | #1484 |
| `graphql-trpc` | #1485 |
| `stacking` | #1486 |
| `overflow` | #1487 |
| `focus-contrast` | #1488 |
| `server-log` | #1594 |

## Chromium 159.0.8154.113

`devtools_frontend_revision` is `40da9a2f224cd64c35cc55d804891e70885339ba`.

On a Chromium `src` checkout, after sync:

```
python3 /path/to/shaar/scripts/stage-shaar-devtools-frontend.py \
  --destination third_party/devtools-frontend/src/front_end/panels/shaar
git apply /path/to/shaar/ThirdParty/ChromiumEngine/patches/0064-shaar-devtools-theme-157.patch
git apply /path/to/shaar/ThirdParty/ChromiumEngine/patches/0065-shaar-devtools-frontend-registration.patch
```

On the standalone checkout, stage into `front_end/panels/shaar` and apply the
registration patch with `-p4`. `0064` also touches Chromium browser files, so
it stays on the Chromium tree.

`0064` is the 155 theme rewritten against this frontend. `0065` imports
`shaar-meta.js` once. The proof panel is `build-info`, titled Shaar, and lists
the overlay id, the Chromium version, and the frontend revision.

How to build a panel: [Shaar DevTools frontend panel](../../../Notebook/Developer_Tools/Shaar_DevTools_Frontend_Panel.md).
