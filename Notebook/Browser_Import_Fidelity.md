# Browser import fidelity

Profile and export import lives in `Sources/BrowserCore/BrowserImport*.swift` and `BrowserProfileImporters.swift` (issue #3846).

- Safari: real `Bookmarks.plist` leaves keep their title in `URIDictionary.title`; `Title` is only a fallback. The top-level `BookmarksBar` and `BookmarksMenu` lists are not user folders and are dropped from folder paths (deeper folders with those names stay). `com.apple.ReadingList` items and `WebBookmarkTypeProxy` nodes (History) are skipped. The `SafariBookmarksRealShape.plist` fixture has the real shape; the older simplified fixture only covers the fallback.
- History is optional: when the history database cannot be read but bookmarks were, the batch keeps the bookmarks and carries `BrowserImportWarning.historyUnavailable`. With no bookmarks the error still throws.
- History over the 100,000-row limit imports the newest visits (queries order by visit time descending and stop at the limit) and the batch carries `.historyTruncated`. Other queries still throw `tooManyRows`. `BrowserImportBatch.isPartial` is true when either warning is present.
- Firefox: places entries under the `tags________` root are skipped in both the SQL path (the query reads `moz_bookmarks.guid`) and the JSON backup walk, because tag entries duplicate the real bookmark under a folder per tag.
- The Library import preview keeps `batch.warnings` beside the items and shows one line per warning under the summary (`BrowserImportWarningCopy`, Panels catalog, English and Hebrew): unreadable history says only bookmarks will be imported; truncated history says only the most recent visits will be imported. The localization captures render both states (`v02-import-history-unavailable.png`, `v02-import-history-truncated.png`) in each language. Reviewed captures from the hosted localization stage (run 50254628338): `Assets/Browser_Import_Warnings/history-{unavailable,truncated}-{en,he}.png`.
- `BrowserProfileList` lists the profiles in the data folder of Chrome, Edge, Brave (`Local State`, `profile.info_cache`) and Firefox (`profiles.ini`, and the newer profiles in `Profile Groups/<StoreID>.sqlite`). It takes only real folders inside that folder: no links, no path that leads out. It is tested with invented folders and not used by the window yet.
- macOS 27 keeps other apps out of the data folders of Chrome, Edge, Brave and Firefox and does not ask the person. This is reported by other developers and not documented by Apple. A file or folder that macOS refuses gives `ImportError.accessDenied`, which names the place in System Settings.
- A browser can keep its history database locked for as long as it runs: Firefox does (`storage.sqlite.exclusiveLock.enabled`), and Chromium's databases lock by default. So `BrowserImportSnapshot` copies the file with its `-wal` and `-journal` files and only opens the copy, which takes in what waits in them. It copies again when a file changed meanwhile, up to ten times. Nothing is written beside the original. Tested with invented locked databases, not with a running browser.
- The engine refuses a history request with more than 5,000 pages or 4 MiB, and a page with more than 1,000 visits, an address over 16 KiB or a title over 8,192 bytes. `BrowserImport.historyParts` stays within these limits: it sends several requests, spreads the visits of one page over several rows, shortens the title and leaves out the address. Repeated visits are skipped by the engine, so a second import after a failure adds nothing twice. The engine knows four sources; `BrowserImportSource.engineName` gives the one to send. `history_import` imports such a history in a real window ([[Real_Window_Tests]]).

## Spaces, folders and pinned tabs from Arc

`ArcSidebar.swift`, `ArcSidebarReader.swift` and `ArcExportReader.swift` read them, `WorkspaceSidebarImport.swift` adds them, `ImportGate*.swift` is the window and `Gate*.swift` its picture (issue #4339).

- Arc keeps its sidebar in `StorableSidebar.json` in its folder in Application Support. The format has no description by its maker. The reader was built from public descriptions and tested with an invented sidebar, never with a real one, so every part of the file is optional.
- `childrenIds` gives the order. Items without a listed child are found by `parentID`. Each item is taken once, so a circle ends. Limits: 500 Spaces, 5,000 folders, 20,000 tabs, 32 levels. Favorites are read first and open tabs last, so open tabs never take the room of something the person saved.
- Entries of an unknown kind are counted and what is in them still arrives. Addresses go through `LibraryAddress.destination` like all imports.
- The identity of an imported Space is a hash of the browser and the identity there. That is how a second import knows its Spaces, without a new field in the saved file. A second copy gets a random identity.
- `BrowserWorkspace.importSidebar` changes a copy, checks it and takes it over in one step for all windows. Imported folders arrive closed and no Space gets a selected tab, so no page loads before a click. The window that asked goes to the first new Space and gets the open tabs.
- A profile has room for 12 Favorites. The others arrive as pinned tabs in a folder named Favorites, in the first imported Space of that profile.
- Undo is on the welcome page. It asks first if a tab was added, moved or used, and goes back to the Space from before. A new profile that is empty afterwards is deleted the same way as in Settings, with its saved data.
- The Developer ID version reads the usual folder after the click on Arc. The App Store version asks for it in the file panel, because its sandbox opens nothing else.

## The gate

- `GateShape` and `GateCamera` hold the form in one-point perspective. An arch stays an arch in it, so everything is drawn as filled paths in a `Canvas`. Only the two landscapes in `Resources/Gate` are pictures. The picture of the front hides another gate and a sun behind our gate, so it must not be drawn larger than the gate. Other windows continue its sky and mirror its edges.
- `ImportGateWalk` says where stones, sidebar and window are at each moment. The import is complete before the walk starts, so a click, Return or Escape can end it. With Reduce Motion there is none.
- `ImportGateModel.isOver(whenShowing:)` closes the gate when a page comes to the front. The import and its Undo change the selection too and must not close it.
- The walk writes its pictures per second and longest gap to the log, category `import`. The window scenario `arc_import` keeps them.
- Tests draw every step without a window. With `SHAAR_GATE_CAPTURE` the pictures stay in that folder.

Related: [[Bookmark_History]].
