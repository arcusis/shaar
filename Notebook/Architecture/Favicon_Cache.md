# Favicon cache

Favorites, pinned tabs and ordinary tabs keep their last known site icon so the sidebar can show it before that page loads again, including for sleeping tabs and tabs restored at launch.

`FaviconCache` stores one PNG per item under `favicons/<profile UUID>/<item UUID>.png` in the application support directory, next to `workspace.json`. Favorites are keyed by Favorite ID, pinned tabs by their shared pin ID, and ordinary tabs by their tab ID, so every window, including new ones, restores the same icon. Profiles never share entries.

`BrowserEngine` asks Chromium for an icon when a tab changes. The live icon updates immediately. Since #3773, `BrowserStore.remembersFavicon(forTab:)` is true for every non-private page: regular tabs, pinned tabs and Favorites. The cache is written only after the page stops loading, and only when that saved image changed. Private windows never write to disk and never read the cache; they show the live icon while the page is open.

The saved file records the site host beside the PNG. An empty query for that same site, or a query that names no site, leaves the icon in place. A different site with no icon removes the live icon and the saved file, including on the first query after a restart. A loading query does not write or remove the file. A PNG saved before the host file existed is skipped at launch and returns when the page loads again. Pinning a tab, unpinning it, saving a Favorite, or turning a Favorite back into a tab copies the shown icon onto the new key after the workspace save.

The main actor compares fixed-size sRGB pixels and publishes live changes immediately. A serial queue scans the saved files, encodes PNGs, and writes or removes each pair in order. During the initial scan, newer live icons, host changes and removals take precedence over saved entries. Quit drains pending writes.

## Host fallback

A sleeping or newly restored tab may have no icon under its own tab ID. `FaviconCache.icon(forHost:profileID:)` then returns the icon of any saved item in the same profile whose recorded site host matches the tab's host, so the sidebar shows the site icon instead of the generic globe. The fallback never crosses profiles.

## Limits and pruning

Profiles hold at most 512 icons, and files above 64 KB are ignored at launch. `BrowserWorkspace.faviconItemIDs` lists every saved Favorite and tab, and `FaviconCache.retain` drops icons whose item no longer exists, including those of deleted profiles and closed tabs.

Related: [[Profile_Favorites]], [[Managed_Workspace_Persistence]], [[Sidebar_Tab_Organization]].
