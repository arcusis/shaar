# Network rules project folder

The Network rules drawer (`front_end/panels/shaar/network-rules/`) can keep a site's rules with a project folder instead of with the site (#1597). This replaces the project folder that the retired SwiftUI Sources panel set for network rules (#1203).

## How it works

The **Rules for** menu in the drawer toolbar lists **This site**, one **Project: <folder>** item per DevTools Workspace folder, and **Add folder…**. The choice is saved per site and stays across navigations and DevTools restarts. Every site set to the same folder shares one saved rule list, so a front end on one port and its API on another use the same rules. Switching back to **This site** brings back the site's own rules; neither list is deleted. Folders that share a last path part get parent parts in the menu (`a/app`, `b/app`); a native macOS select popup does not show an option's `title`.

Each inspected tab has its own DevTools window with its own copy of the settings, read when it opened. Sharing across open tabs is therefore not live: the drawer reads both settings again from the host (`Setting.forceGet`, which calls `getPreference`) when it is shown, after a navigation and before each save. A save applies one change to that fresh copy and writes only the setting it touched, so it does not overwrite what another window saved for other sites or folders. A tab whose drawer stays open keeps intercepting with the rules it last read until one of those three things happens.

The folders are the Workspace folders from `Persistence.IsolatedFileSystemManager`, project folders only (no Overrides or Snippets folders). **Add folder…** calls `addFileSystem()`, the same Chromium flow as Sources > Workspace > Add folder: the system folder panel (`SelectFileDialog`), then Chromium's access confirmation (`DevToolsUIBindings::HandleDirectoryPermissions`). The added folder also maps local files in Sources, and Chromium resolves source maps itself, so Shaar has no file-mapping or source-map code of its own. A folder removed from the Workspace stays in the menu for the sites that still use it, and its rules keep working: the rules only use the folder URL as a key and never read files from it.

## Storage

Two DevTools settings, both `schemaVersion` 1:

- `shaar.network-rules`: `sites`, site origin to its own rule document, unchanged.
- `shaar.network-rules.projects`: `projects`, Workspace folder URL (`file:///work/app`) to a rule document, and `siteProjects`, site origin to the folder URL it uses.

Project data has its own setting because builds before #1597 rewrite all of `shaar.network-rules` as `{schemaVersion, sites}` on every save. Kept there, project lists and folder choices would be lost after a Sparkle rollback or downgrade; in their own setting an older build never touches them. A profile saved before this change has only `shaar.network-rules` and reads unchanged. `NetworkRulesScope.readStore` drops a link whose key is not a site origin or whose folder is not a `file:///` URL below the root, at most 4,096 bytes. Rule documents in both maps use the same validation and exchange format as Import and Export.

## Engine boundary

`models/persistence:bundle` is not visible to `panels/shaar` upstream, so `0065-shaar-devtools-frontend-registration.patch` adds `"../../panels/shaar/*"` to its visibility list. Without that line `gn gen` fails with "Dependency not allowed". `Tests/ShaarEngineSourceBuildTests/test_devtools_frontend_157.py` pins the hunk. The shipping app gets the menu only from an engine built with this overlay and patch.

Changing 0065 changes its digest in `source-build.json`, and the pinned engine archive's patch receipt no longer matches. `scripts/fetch-engine.sh` runs `engine_patches.py --verify-archive` on every call, cached archive or not, so `bundle-app.sh`, `release.sh` and `prove-shipping-isolation.sh` fail with "patch receipt does not match full pinned series" until an engine built with the new 0065 is pinned. A green Fast gates run proves nothing here: `source-checks.yml` only calls `fetch-engine.sh` when its engine cache is empty. An overlay change that edits 0065 lands together with the engine pin that includes it, or after it, never alone.

## Verification

The unit tests run in the standalone `devtools-frontend` checkout described in [[Shaar_DevTools_Frontend_Panel]]: `NetworkRulesScope.test.ts` covers the store, and `NetworkRulesView.test.ts` drives the view through the **Rules for** menu's `change` events with a stand-in folder source, simulates a second DevTools window writing to a shared host store, and tests `WorkspaceProjectFolders` against a stub manager and against the real `IsolatedFileSystemManager` with Chromium's `<selection cancelled>` and `<permission denied>` replies, which resolve Add folder to `null`. A headless capture loaded the built frontend into Chrome for Testing 157 against two loopback sites and checked that a project rule mocks a real request from both sites while each site's own rules stop applying. That capture uses the stock theme and a folder URL set through `useProjectFolder`, because the hosted frontend has no Workspace host. The system folder panel and Chromium's access confirmation inside Shaar need a visible window and an engine build, and are not covered. In the App Store build Chromium keeps Workspace folders as plain paths in `devtools.file_system_paths`, with no security-scoped bookmark, so the folder may need to be added again after a relaunch before Sources can read it; the rules themselves do not depend on that access.

Related: [[Shaar_DevTools_SwiftUI_Retirement]], [[Shaar_DevTools_Frontend_Panel]].
