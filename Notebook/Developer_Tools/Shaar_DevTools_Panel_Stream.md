# DevTools panel stream

Chromium can record console events and network requests for a single tab without opening DevTools. The `pageRecordRequest` method in `ChromiumBridge` opens and closes recordings and retrieves response bodies. Events arrive through `onDevToolsPanelEvent`. [[Localhost_Studio]] describes shared subscriptions. The bridge only passes on events of a regular tab that is in the named profile and window; private tabs have no counterpart.

## Source contract in `shaar_devtools_panel.cc`

These limits come from source inspection. Runtime verification depends on the engine build.

- A tab has one recording. Opening it again answers with the same `leaseID`. It ends when the tab closes or moves to another window; the next open then gives a new `leaseID`.
- A new recording begins with what the console of the page still holds.
- Events lack timestamps. Text is truncated at 4 KB. Queue overflow beyond 256 events emits a loss notification and keeps the recording active.
- An uncaught error carries what the page's console would say and where it was (patch `0223`).
- Values of the headers with cookies and sign-in data are replaced before they reach the app.
- Response bodies are limited to 1 MB and to requests since the last navigation, excluding the document itself.
- Only the main page and frames in its process are covered.
- The recording switches on the debugger of the engine and tells it to skip every pause, so a page that runs `debugger` does not stop (patch `0222`).

Related: [[Engine_Layer]], [[Shaar_DevTools_Frontend_Panel]], [[Agent_Page_Record]].
