# Browser import fidelity

Profile and export import lives in `Sources/BrowserCore/BrowserImport*.swift` and `BrowserProfileImporters.swift` (issue #3846).

- Safari: real `Bookmarks.plist` leaves keep their title in `URIDictionary.title`; `Title` is only a fallback. The top-level `BookmarksBar` and `BookmarksMenu` lists are not user folders and are dropped from folder paths (deeper folders with those names stay). `com.apple.ReadingList` items and `WebBookmarkTypeProxy` nodes (History) are skipped. The `SafariBookmarksRealShape.plist` fixture has the real shape; the older simplified fixture only covers the fallback.
- History is optional: when the history database cannot be read but bookmarks were, the batch keeps the bookmarks and carries `BrowserImportWarning.historyUnavailable`. With no bookmarks the error still throws.
- History over the 100,000-row limit imports the newest visits (queries order by visit time descending and stop at the limit) and the batch carries `.historyTruncated`. Other queries still throw `tooManyRows`. `BrowserImportBatch.isPartial` is true when either warning is present.
- Firefox: places entries under the `tags________` root are skipped in both the SQL path (the query reads `moz_bookmarks.guid`) and the JSON backup walk, because tag entries duplicate the real bookmark under a folder per tag.
- Not yet wired: the Library import preview reads `batch.items` only and does not show the warnings.

Related: [[Bookmark_History]].
