# Engine history operations

The history module defines per-Profile requests, argument keys and response schemas. The code is in `layer/chrome/browser/shaar/history/`; the general rules are in [[Engine_ABI_Conventions]].

Every operation requires one regular Profile and `schemaVersion: 1`. Private sessions return `SHAAR_PRIVATE_DISALLOWED`. A change in the history is reported as `SHAAR_EVENT_HISTORY` with the profile's ID.

| Operation | Arguments and result |
| --- | --- |
| `SHAAR_OP_HISTORY_QUERY` | `{maxUrls: 1..5000, maxVisitsPerUrl: 1..50, search?}`. Result `{entries: [{url, title, visitCount, visits: [epoch ms]}]}`. |
| `SHAAR_OP_HISTORY_DELETE` | One of: `{urls: [1..500 addresses]}`, result `{deleted}`; `{all: true}`, result `{all: true}`; `{from?, to?}` in epoch ms with at least one of them, for visits from `from` until just before `to`, result `{between: true}`; `{website}`, a host in lower case without `www.`, for the pages of exactly this host, result `{website}`. |
| `SHAAR_OP_HISTORY_INSERT` | `{source: safari, chrome, arc or firefox, pages: [{url, title?, visits: [epoch ms]}]}`, only `http` and `https`, at most 5,000 pages or 4 MiB, at most 1,000 visits for a page. A visit within 1 s of one that is there counts as a duplicate. Result `{accepted, insertedVisits, duplicateVisits, rejected: [{index, code}]}`. |
| `SHAAR_OP_HISTORY_WATCH`, `_UNWATCH` | `{}`, result `{subscriptionId}`; `{subscriptionId}`, result `{}`. |
| `SHAAR_OP_HISTORY_KEEP` | `{days: 1..36500}`, result `{days}`. Applies the retention limit immediately and to future visits. Until the app has sent it, nothing is deleted by age. |
| `SHAAR_OP_HISTORY_DAYS` | `{after?, before?, search?, website?, enoughVisits?: 1..5000 (500), searcher?}`. Result `{visits: [{url, title, time}], nextBefore?, oldest?}`, newest first. Each URL appears once per local day at its last visit time. Results include the entire day that reaches `enoughVisits`. Pass `nextBefore` as `before` for the next page. Each `search` term must match the title or URL, ignoring case and accents. A new request ends the last one with the same `searcher` with `SHAAR_CANCELLED`. |
| `SHAAR_OP_HISTORY_COUNT_DAYS` | As `SHAAR_OP_HISTORY_DAYS` without `enoughVisits`. Result `{days: [{start, pages}]}`: each local day with visits, newest first, and how many addresses the list has for it. Use separate `searcher` IDs for counts and lists to prevent mutual cancellation. |

A full deletion counts remaining visits before replying. It includes visits omitted from queries, such as HTTP 404 responses, and preserves downloads.

The app side is described in [[Bookmark_History]].
