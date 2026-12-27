# History timeline

Command-Y opens daily history for one Profile in the window’s page card and adds a sidebar row below “New tab”. Daily history requires ABI minor 35 (`knowsHistoryByDay`). Earlier engines route Command-Y to the Library.

## Data flow

- `HistoryDays` in BrowserCore combines engine visits with archived closed tabs ([[Closed_Tab_Recovery]]) without window, engine or file dependencies.
- `HistoryTypedTime` parses English and Hebrew temporal queries such as “yesterday”, “12 April” and “last spring”.
- `HistorySource` queries and deletes engine records. `HistoryPageModel` holds window-local state for `HistoryPageView` and its subviews.
- `BrowserStoreHistoryPage.swift` controls presentation and menu command routing.

## Grouping and removal

Group each URL once per local calendar day using the later of the last visit and last closure. The engine and app use the Mac’s calendar and time zone. Every search term must match the title or URL across the full retention period.

The engine lacks Space metadata for visits. Each Space displays Profile-wide visits alongside its own closed tabs, excluding reopened tabs. Private windows retain neither and omit the History page.

URL deletion spans all days because the engine lacks per-day URL deletion. Removing a page, day or website also clears matching closed tabs. Hide a deleted page or day immediately. Commit the deletion when Undo expires after six seconds, the next deletion begins or the page or window closes.

## Query scheduling

The engine serializes history queries. A historical measurement with 300,000 visits recorded 0.04 s for the latest 500 entries and 1.34 s for all daily counts. Request the list first, then populate the chart in three-month intervals. A new visit refreshes today’s count after pending list work finishes. Deletion invalidates all daily counts.

A new list request cancels a search count using the same `searcher`. Treat `SHAAR_CANCELLED` as expected and retain the previous list.

`HistoryPageVisualTests` renders English and Hebrew layouts offscreen in light and dark modes under `build/Verification/history-page`.

See [[Bookmark_History]] and [[Engine_Module_history]].
