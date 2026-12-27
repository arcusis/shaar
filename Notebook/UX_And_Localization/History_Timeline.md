# History page

Command-Y shows the history of one profile day by day, in the card of the window and with its own row under "New tab". It needs an engine with ABI minor 35 (`knowsHistoryByDay`). With an older engine Command-Y opens the Library as before.

## Parts

- `HistoryDays` (BrowserCore) joins the visits that the engine lists with the closed tabs of the archive ([[Closed_Tab_Recovery]]). It is a value without a window, an engine or a file.
- `HistoryTypedTime` (BrowserCore) reads "yesterday", "12 April" or "last spring" in the search, in English and Hebrew.
- `HistorySource` asks the engine and deletes. `HistoryPageModel` holds what one window shows. `HistoryPageView` and the views beside it draw it.
- `BrowserStoreHistoryPage.swift` decides when the page is in front and which menu commands are for it.

## Rules

- A page is one address on one day, at the later of its last visit and its last close on that day. An address that was read on three days is there three times.
- Days follow the calendar and time zone of the Mac, in the app and in the engine.
- Every word of a search has to be in the title or the address. The search covers the whole kept time.
- The engine does not know in which Space a page was visited, so a Space shows its own closed tabs and all visited pages of its profile. A tab that is open again is not listed as closed.
- Private windows save neither visits nor closed tabs, and have no History page.
- Deleting a page deletes the address on all days, because the engine knows no other way. Deleting a page, a day or a website also deletes its closed tabs.
- The page takes a deleted page or day away at once. The engine deletes it when the note with Undo goes away: after six seconds, with the next deletion, or when the page or window closes.

## Order of the questions

An engine answers one question about a history after the other. Measured with 300,000 visits, the newest 500 take 0.04 s and the count of all days 1.34 s. So the list always comes first, and then the bars, in parts of three months. A visit counts only today again, and a deletion counts every day again. A new list ends the count of search results, because both have the same `searcher`; that answer, `SHAAR_CANCELLED`, is no failure and leaves the old list in place. A visit that comes while a list loads waits for it.

`HistoryPageVisualTests` draws the page without a window, in English and Hebrew, light and dark, to `build/Verification/history-page`.

Related: [[Bookmark_History]], [[Engine_Module_history]].
