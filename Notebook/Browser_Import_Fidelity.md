# Browser import fidelity

Profile and export import lives in `Sources/BrowserCore/BrowserImport*.swift` and `BrowserProfileImporters.swift`.

- Safari: real `Bookmarks.plist` leaves keep their title in `URIDictionary.title`; `Title` is only a fallback. The top-level `BookmarksBar` and `BookmarksMenu` lists are not user folders and are dropped from folder paths (deeper folders with those names stay). `com.apple.ReadingList` items and `WebBookmarkTypeProxy` nodes (History) are skipped. The `SafariBookmarksRealShape.plist` fixture has the real shape; the older simplified fixture only covers the fallback.
- History is optional: when the history database cannot be read but bookmarks were, the batch keeps the bookmarks and carries `BrowserImportWarning.historyUnavailable`. With no bookmarks the error still throws.
- History over the 100,000-row limit imports the newest visits (queries order by visit time descending and stop at the limit) and the batch carries `.historyTruncated`. Other queries still throw `tooManyRows`. `BrowserImportBatch.isPartial` is true when either warning is present.
- Firefox: places entries under the `tags________` root are skipped in both the SQL path (the query reads `moz_bookmarks.guid`) and the JSON backup walk, because tag entries duplicate the real bookmark under a folder per tag.
- The Library import preview keeps `batch.warnings` beside the items and shows one line per warning under the summary (`BrowserImportWarningCopy`, English and Hebrew).
- `BrowserProfileList` lists the profiles in the data folder of Chrome, Edge, Brave (`Local State`, `profile.info_cache`) and Firefox (`profiles.ini`, and the newer profiles in `Profile Groups/<StoreID>.sqlite`). It takes only real folders inside that folder: no links, no path that leads out. A name that the browser gave to the only profile counts as none.
- `BrowserProfileTabs` reads the tabs of a profile into `ForeignTabs`, which makes one `ImportedSpace` of them. A tab group becomes a pinned folder, without its color. Chrome, Edge and Brave: the newest `Sessions/Session_<time>` with web pages, else the addresses in `pinned_tabs` of `Preferences`. Firefox: `sessionstore.jsonlz4`, or the files in `sessionstore-backups` while it runs, with its saved groups. Groups that Chrome or Edge saved and closed are in a sync database and stay out. These browsers often write down a tab before its page has a title; the title then comes from the history.
- `ImportedBrowser` gives all of it for the gate: the profiles with a Space each, their bookmarks and history, and the profiles whose tabs could not be read.
- Chrome 159 writes the session file twice, readable and encrypted (`Sessions_Encrypted`), and its source has a further stage that writes only the encrypted one. Firefox 162 can encrypt its file too, switched off. An encrypted file is refused, because its key belongs to the other browser. Bookmarks and history are read apart from the tabs, so they do not depend on it.
- macOS 27 keeps other apps out of the data folders of Chrome, Edge, Brave and Firefox and does not ask the person. This is reported by other developers and not documented by Apple. A file or folder that macOS refuses gives `ImportError.accessDenied`, which names the place in System Settings.
- A browser can keep its history database locked for as long as it runs. So `BrowserImportSnapshot` copies the file with its `-wal` and `-journal` files and only opens the copy, which takes in what waits in them. It copies again when a file changed meanwhile, up to ten times. Nothing is written beside the original.
- `LibraryImport` puts the bookmarks and the history of `ImportedBrowser` into profiles, also new ones: it loads the profile, asks for its bookmarks and adds only then. What was in the bookmarks bar goes to the bar (`BrowserImportItem.isInBar`), and comes first when there is not room for all. `AccountBookmarks` is read beside `Bookmarks`; it holds the bookmarks of a signed-in account. One result for all profiles has the numbers, what failed and how many had no room. `addWhatIsMissing` compares with the list of the engine, so nothing comes twice. Undo takes out what is still as it arrived (`BookmarkImportReceipt`); the history stays. The Library window keeps its own import and puts everything into Other Bookmarks.
- The engine lists at most 10,000 entries or 1 MiB of bookmarks and past that none. `BookmarkRoom` counts both and is the one place for these limits. `LibraryImportProbe` checks it in the real engine with 12,000 bookmarks.
- The engine refuses a history request with more than 5,000 pages or 4 MiB, and a page with more than 1,000 visits, an address over 16 KiB or a title over 8,192 bytes. `BrowserImport.historyParts` stays within these limits: it sends several requests, spreads the visits of one page over several rows, shortens the title and leaves out the address. Repeated visits are skipped by the engine, so a second import after a failure adds nothing twice. The engine knows four sources; `BrowserImportSource.engineName` gives the one to send. `history_import` imports such a history in a real window ([[Real_Window_Tests]]).

## Spaces, folders and pinned tabs from Arc

`ArcSidebar.swift`, `ArcSidebarReader.swift` and `ArcExportReader.swift` read them, `WorkspaceSidebarImport.swift` adds them, `ImportGate*.swift` is the window and `Gate*.swift` its picture.

- Arc keeps its sidebar in `StorableSidebar.json` in its folder in Application Support. The format has no description by its maker. The reader was built from public descriptions, so every part of the file is optional.
- `childrenIds` gives the order. Items without a listed child are found by `parentID`. Each item is taken once, so a circle ends. Limits: 500 Spaces, 5,000 folders, 20,000 tabs, 32 levels. Favorites are read first and open tabs last, so open tabs never take the room of something the person saved.
- Entries of an unknown kind are counted and what is in them still arrives. Addresses go through `LibraryAddress.destination` like all imports.
- The identity of an imported Space is a hash of the browser and the identity there. That is how a second import knows its Spaces, without a new field in the saved file. A second copy gets a random identity.
- `BrowserWorkspace.importSidebar` changes a copy, checks it and takes it over in one step for all windows. Imported folders arrive closed and no Space gets a selected tab, so no page loads before a click. The window that asked goes to the first new Space and gets the open tabs.
- A profile has room for 12 Favorites. The others arrive as pinned tabs in a folder named Favorites, in the first imported Space of that profile.
- Undo is on the welcome page. It asks first if a tab was added, moved or used, and goes back to the Space from before. A new profile that is empty afterwards is deleted the same way as in Settings, with its saved data.
- The Developer ID version reads the usual folder after the click on Arc. The App Store version asks for it in the file panel, because its sandbox opens nothing else.

## The gate

- Arc, Chrome, Edge and Firefox come through the gate. Safari and Brave keep the file chooser. Browsers with an app on this Mac stand first; only the app is looked for, and no data is read before the click.
- A profile of Chrome, Edge or Firefox is one Space with one stone. Its bookmarks and history go through the engine after the workspace (`ImportGateLibrary`, `LibraryImport`), into the profile that `targetProfileIDs` names. They go on when the person closes the gate; a failure is then told in the window.
- Nothing hides a failure: what did not arrive is on the welcome page with Try Again. Bookmarks beyond the limit of the engine have a number and no button, because another try does not help.
- History stays after Undo in a profile that was there before, so the gate asks first and says it.
- macOS 27 can refuse the folder of another browser without a question. `ImportGateModel.Step.refused` leads to System Settings, and to the folder or a file by hand. If the chosen folder is refused too, only System Settings is left.
- `GateShape` and `GateCamera` hold the form in one-point perspective. An arch stays an arch in it, so everything is drawn as filled paths in a `Canvas`. Only the two landscapes in `Resources/Gate` are pictures. The picture of the front hides another gate and a sun behind our gate, so it must not be drawn larger than the gate. Other windows continue its sky and mirror its edges.
- `ImportGateWalk` says where stones, sidebar and window are at each moment. The import is complete before the walk starts, so a click, Return or Escape can end it. With Reduce Motion there is none.
- `ImportGateModel.isOver(whenShowing:)` closes the gate when a page comes to the front. The import and its Undo change the selection too and must not close it.
- The walk writes its pictures per second and longest gap to the log, category `import`. The window scenario `arc_import` keeps them.
- Tests draw every step without a window. With `SHAAR_GATE_CAPTURE` the pictures stay in that folder.

Related: [[Bookmark_History]].
