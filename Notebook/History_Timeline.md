# History timeline

`HistoryTimeline` in BrowserCore joins visited pages and closed tabs into one list, the newest first. It is a value without a window, an engine or a file: it gets the visits, the tabs of the archive ([[Closed_Tab_Recovery]]), the Spaces with their profiles, the open tabs and a filter. No view shows it yet.

- A page is one address in one profile. It appears once, with its last visit and the tab with it that was closed last, at the later of the two dates.
- Groups: Today, Yesterday, the weekday for two to six days ago, Last week for 7 to 13 days, "2 weeks ago" to "5 weeks ago", then months. They follow the calendar and time zone of the Mac.
- Filters: one Space or all, website, dates, and words. Every word has to be in the title or the address. The engine does not know in which Space a page was visited, so a Space shows its own closed tabs and all visited pages of its profile.
- A closed tab outlives its Space, but not its profile. A tab that is open again is not listed as closed.
- Private windows save neither visits nor closed tabs, so nothing of them can appear.

## Limits of the engine

Read in the source of the pinned Chromium 157, not measured: visits are deleted after 90 days (`kExpireDaysThreshold` in `history_backend.h`), so only closed tabs reach further back. One answer lists at most 5,000 addresses and at most 10,000 visits, so a person who visits the same pages very often gets fewer addresses. The search covers all visits.

For a later engine:

- `SHAAR_OP_HISTORY_QUERY` could take `beforeTime` in epoch milliseconds and set `QueryOptions::end_time`. The app would ask for the next page with the date of its oldest row and drop addresses it already has. The key needs a new ABI minor, because an older engine refuses unknown keys. It also needs a test for visits with the same time at the edge of a page.
- Keeping visits longer means another value for `kExpireDaysThreshold`, or a setting that is passed to `StartExpiringOldStuff`. The history file then grows with the time it covers: a year needs about four times the space of 90 days for the same browsing. The size per visit should be measured on a real profile first. Address suggestions and the text search read the same tables and get slower with them.

Related: [[Bookmark_History]], [[Engine_Module_history]].
