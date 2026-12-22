# Record of a page for AI agents

`AgentPageRecord` holds what one page wrote to its console and what it asked the network for. The engine reports both as events, see [[Shaar_DevTools_Panel_Stream]].

- Every entry has a number that only grows, also when a tab is recorded a second time. An answer ends with `next`; an agent that asks with that number gets only what is new to it. So several agents can read one tab without knowing of each other.
- It keeps the last 1,000 messages and 1,000 requests. `isIncomplete` says that something is missing, because it was too old or because the engine had to drop events.
- The events have no time. The times are those at which the app got them.
- A redirect is two requests. The second report that the engine gives for the request of a page is not listed again.
- A new recording brings the messages that the console of the page still holds, with new numbers. The requests stay.

Related: [[Shaar_DevTools_Panel_Stream]], [[Agent_Background_Pages]].
