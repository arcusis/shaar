# Network rules project folder

The Network rules drawer (`front_end/panels/shaar/network-rules/`) can keep a site's rules with a project folder instead of with the site (#1597). This replaces the project folder that the retired SwiftUI Sources panel set for network rules (#1203).

## How it works

The **Rules for** menu in the drawer toolbar lists **This site**, one **Project: <folder>** item per DevTools Workspace folder, and **Add folder…**. The choice is saved per site and stays across navigations and DevTools restarts. Every site set to the same folder shares one rule list, so a front end on one port and its API on another use the same rules. Switching back to **This site** brings back the site's own rules; neither list is deleted.

The folders are the Workspace folders from `Persistence.IsolatedFileSystemManager`, project folders only (no Overrides or Snippets folders). **Add folder…** calls `addFileSystem()`, the same Chromium flow as Sources > Workspace > Add folder: the system folder panel (`SelectFileDialog`), then Chromium's access confirmation (`DevToolsUIBindings::HandleDirectoryPermissions`). The added folder also maps local files in Sources, and Chromium resolves source maps itself, so Shaar has no file-mapping or source-map code of its own. A folder removed from the Workspace stays in the menu for the sites that still use it, and its rules keep working: the rules only use the folder URL as a key and never read files from it.

## Storage

The rules stay in the `shaar.network-rules` DevTools setting, `schemaVersion` 1:

- `sites`: site origin to its own rule document, as before.
- `projects`: Workspace folder URL (`file:///work/app`) to a rule document.
- `siteProjects`: site origin to the folder URL it uses.

A store saved before this change has only `sites` and reads unchanged. `NetworkRulesScope.readStore` drops a link whose key is not a site origin or whose folder is not a `file:///` URL below the root, at most 4,096 bytes. Rule documents in both maps use the same validation and exchange format as Import and Export.

## Engine boundary

`models/persistence:bundle` is not visible to `panels/shaar` upstream, so `0065-shaar-devtools-frontend-registration.patch` adds `"../../panels/shaar/*"` to its visibility list. Without that line `gn gen` fails with "Dependency not allowed". `Tests/ShaarEngineSourceBuildTests/test_devtools_frontend_157.py` pins the hunk. The shipping app gets the menu only from an engine built with this overlay and patch.

## Verification

The unit tests run in the standalone `devtools-frontend` checkout described in [[Shaar_DevTools_Frontend_Panel]]: `NetworkRulesScope.test.ts` covers the store, and `NetworkRulesView.test.ts` drives the view with a stand-in folder source. A headless capture loaded the built frontend into Chrome for Testing 157 against two loopback sites and checked that a project rule mocks a real request from both sites while each site's own rules stop applying. That capture uses the stock theme and a folder URL set through `useProjectFolder`, because the hosted frontend has no Workspace host. The system folder panel and Chromium's access confirmation inside Shaar need a visible window and an engine build, and are not covered. In the App Store build Chromium keeps Workspace folders as plain paths in `devtools.file_system_paths`, with no security-scoped bookmark, so the folder may need to be added again after a relaunch before Sources can read it; the rules themselves do not depend on that access.

Related: [[Shaar_DevTools_SwiftUI_Retirement]], [[Shaar_DevTools_Frontend_Panel]].
