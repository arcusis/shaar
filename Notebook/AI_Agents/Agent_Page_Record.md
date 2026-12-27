# Agent page records

`AgentPageRecord` retains console messages and network requests from the [[Shaar_DevTools_Panel_Stream]]. `AgentPageTools` handles `eval`, `console` and `network` responses.

## Cursors and retention

- Sequence numbers increase across recordings. Each consumer passes the previous response’s `next` cursor to retrieve new events independently.
- Retain the latest 1,000 messages and 1,000 requests. Set `isIncomplete` for eviction, engine drops or recording gaps. Moving a tab to another window creates a gap and reloads the page with a new console.
- Use app receipt time because events lack engine timestamps. Console replay entries have no timestamp and carry `isEarlier`. The first plain-script reply marks replay completion and can be delayed by a busy page. On restart, assign replayed entries the prior final message number so existing consumers skip them.
- Redirects produce two requests. The first lacks status and body. Suppress duplicate engine reports for the document. A request can remain `pending` after receiving status until the page reads the response and the engine reports completion.

## Recording lifecycle

`AgentPageRecorder` shares one subscription per tab across agents. Only `console` and `network` initiate recording. Release it five minutes after the last such command. To capture startup, subscribe before reloading and read again afterward. Disabling control or quitting ends all agent recordings and clears retained texts.

Recording can expose a page’s `debugger` statements on engines without pause suppression. Check for stalls on each read and every five seconds while subscribed. If a plain script succeeds but a message to the page itself remains undelivered after three seconds, repeat the script. Stop recording only if the second script succeeds and the message is still missing. Report the interruption once in the next response. Recovery can take about ten seconds.

A busy page or dialog can prevent all script execution. The engine serializes scripts within a tab except while awaiting a promise, so an active agent script can make a pause inconclusive. Keep recording in that case. Compare the pinned engine with the source behavior described in [[Shaar_DevTools_Panel_Stream]].

## Data limits

- Older error events expose only “Uncaught” and a location. A removed page-side collector required a query per error and could misattribute messages. Agents can install listeners through `eval` as described in the guide.
- Prefer recorded response bodies. When unavailable, including for the document, query the page’s retained resource by URL. A `no-store` response may be unavailable. Use `eval` to inspect resulting page state.
- `AgentLongTexts` segments outputs above 20,000 characters and retains the last 20 texts for `more`.
- Scripts execute in the main page. The engine stops CPU-bound execution after 15 seconds and abandons unresolved promises after 35 seconds.

Unit tests substitute the engine. The `agent_page_tools` scenario exercises the native integration in [[Real_Window_Tests]]. See [[Agent_Background_Pages]] and [[AI_Control]].
