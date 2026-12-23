# Script, console and network for AI agents

`AgentPageRecord` holds what one page wrote to its console and what it asked the network for. The engine reports both as events, see [[Shaar_DevTools_Panel_Stream]].

- Every entry has a number that only grows, also when a tab is recorded a second time. An answer ends with `next`; an agent that asks with that number gets only what is new to it. So several agents can read one tab without knowing of each other.
- It keeps the last 1,000 messages and 1,000 requests. `isIncomplete` says that something is missing, because it was too old or because the engine had to drop events.
- The events have no time. The times are those at which the app got them.
- A redirect is two requests. The second report that the engine gives for the request of a page is not listed again.
- A recording begins with the messages that the console of the page still holds. They have no time and are marked `isEarlier`. After an earlier recording of the tab they are not new to those who ask with a number.
- What happens between two recordings of a tab is missing, and `isIncomplete` says so. A move to another window is such a pause too.
- A redirect has no content of its own.

## Recording

`AgentPageRecorder` records one tab, from the first `console` or `network` command in it until five minutes after the last one. All agents share it. No other command starts it, because a page that runs the statement `debugger` stands still while it is recorded; sites that watch for developer tools do that. To see a page from its start, an agent asks once, reloads and asks again. The answer to `eval`, `console` and `network` is made in `AgentPageTools`.

- An uncaught error only says "Uncaught" and where it was. A script in the page that kept the messages was taken out again: it needed a question for every error and could give an error the text of another one. An agent can listen itself with `eval`; the guide says how. The engine knows the message, see [[Shaar_DevTools_Panel_Stream]].
- With every command, and every five seconds while it records, the app asks the page for one message to itself. If none comes in three seconds, the page stands still, most likely at `debugger`. The recording then ends, so that the tab of the user goes on, and the answer says so. A page that is only busy for that long loses its recording too.
- When AI control goes off or Shaar quits, all recordings end and the long texts are forgotten.
- The content of an answer comes from the recording. If the engine has none, which is so for the page itself, it comes from what the open page still holds for that address.
- `AgentLongTexts` gives a text of more than 20,000 characters in parts and keeps the last 20 texts for the command `more`.

## Limits

- A script runs in the main page. The engine stops one that keeps the page busy for 15 seconds, and gives up on a promise after 35 seconds. Read in the engine source, not measured.
- The statement `debugger` in a page stops it for up to eight seconds, until the recording ends, see [[Shaar_DevTools_Panel_Stream]].

## To try on real windows

The unit tests use a stand-in for the engine. These need the real one:

1. `eval` with a value, a promise, an error, `while(true){}` and a promise that never ends.
2. `console` for messages from before the recording, an uncaught error, a rejected promise, and an error right after a page load. The errors must say where they were.
3. `console --wait` ends when a click in the page writes a message.
4. `network` for a page, a script, a redirect, a failed request and a socket, each listed once. The content of the page itself and of a script.
5. Two agents in one tab and one in a tab in the background at the same time.
6. A tab moves to another window between two commands. Nothing is lost for good.
7. A page that runs `debugger`: `eval` and a click must work before the first `console`. After it the page must go on by itself within ten seconds, and the next answer must say why. With the Developer Tools open it must always stop.
8. Five minutes without `console` or `network`: the next answer has `isIncomplete`.
9. A private window gives nothing.

Related: [[Shaar_DevTools_Panel_Stream]], [[Agent_Background_Pages]], [[AI_Control]].
