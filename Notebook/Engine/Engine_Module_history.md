# History operations of the engine

The operations that the app sends for the history of a profile, their keys and their answers. The code is in `layer/chrome/browser/shaar/history/`; the general rules are in [[Engine_ABI_Conventions]].

Every operation needs the scope of one normal profile and `schemaVersion: 1`. A private session gets `SHAAR_PRIVATE_DISALLOWED`. A change in the history is reported as `SHAAR_EVENT_HISTORY` with the profile's ID.

| Operation | Arguments and result |
| --- | --- |
| `SHAAR_OP_HISTORY_QUERY` | `{maxUrls: 1..5000, maxVisitsPerUrl: 1..50, search?}`. Result `{entries: [{url, title, visitCount, visits: [epoch ms]}]}`. |
| `SHAAR_OP_HISTORY_DELETE` | One of: `{urls: [1..500 addresses]}`, result `{deleted}`; `{all: true}`, result `{all: true}`; `{from?, to?}` in epoch ms with at least one of them, for visits from `from` until just before `to`, result `{between: true}`; `{website}`, a host in lower case without `www.`, for the pages of exactly this host, result `{website}`. |
| `SHAAR_OP_HISTORY_INSERT` | `{source: safari, chrome, arc or firefox, pages: [{url, title?, visits: [epoch ms]}]}`, only `http` and `https`, at most 5,000 pages or 4 MiB, at most 1,000 visits for a page. A visit within 1 s of one that is there counts as a duplicate. Result `{accepted, insertedVisits, duplicateVisits, rejected: [{index, code}]}`. |
| `SHAAR_OP_HISTORY_WATCH`, `_UNWATCH` | `{}`, result `{subscriptionId}`; `{subscriptionId}`, result `{}`. |
| `SHAAR_OP_HISTORY_KEEP` | `{days: 1..36500}`, result `{days}`. Deletes what is older, then and from then on. Until the app has sent it, nothing is deleted by age. |
| `SHAAR_OP_HISTORY_DAYS` | `{after?, before?, search?, website?, enoughVisits?: 1..5000 (500), searcher?}`. Result `{visits: [{url, title, time}], nextBefore?, oldest?}`, newest first. An address comes once for each local day, with its last visit on it. An answer ends with the day in which it reaches `enoughVisits`; the next question takes `nextBefore` as `before`. Every word of `search` has to be part of the title or the address, whatever its case and accents. A new request ends the last one with the same `searcher` with `SHAAR_CANCELLED`. |
| `SHAAR_OP_HISTORY_COUNT_DAYS` | As `SHAAR_OP_HISTORY_DAYS` without `enoughVisits`. Result `{days: [{start, pages}]}`: each local day with visits, newest first, and how many addresses the list has for it. Give it another `searcher` than the list, or one ends the other. |

The answer to deleting everything comes after a count of the visits that are left. It deletes also what a query does not list, such as a page that answered with a 404, and leaves the list of downloads.

The app side is described in [[Bookmark_History]].
