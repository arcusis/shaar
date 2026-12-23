# AI control

One switch in Settings lets every program of the same user work in the ordinary profiles and tabs of Shaar. There is no question for a program, a profile or a step. Private windows are never listed, and their ids are answered like ids that do not exist.

## Parts

| Part | Where |
| --- | --- |
| Commands and options, for the tool, MCP and the app alike | `Sources/ShaarAgentProtocol/AgentCommands.swift` |
| Socket: one line of JSON for a request, one for its answer | `AgentSocket.swift`, `AgentServer.swift` |
| The switch | `AgentControl.swift` |
| Which part does which command | `AgentService.swift` |
| Tabs, windows, dialogs, downloads | `AgentTabs.swift` and `AgentTabs+….swift` |
| Sign on a tab, Stop, dialogs of a page | `AgentTabUse.swift` |
| Snapshot, mouse, keys, pictures, waiting | `AgentPages.swift` and `AgentPageInput.swift` |
| Scripts, console, network | `AgentPageTools.swift` |
| Tool `shaar` and `shaar mcp` | `Sources/ShaarCLI` |

A new command is one entry in `AgentCommands.swift` and one case in the part that does it. Help, checks and the MCP tool come from the entry.

## Decisions

- The socket is in the cache folder that macOS gives each user, in a folder only this user can open. Both ends also ask the system for the user at the other end. No web page and nothing from the network can reach it.
- Each command is a connection of its own. If the caller hangs up, the work for it stops.
- A name such as `e14` belongs to one element until the document changes and is never given to another one. A click on an old name fails and does not hit something else.
- Texts and names come from the accessibility tree of the engine ([[Agent_Background_Pages]] has the rest of the engine side).
- Filling selects the content of the field and types over it. Dates, colors and sliders get their value from a script.
- What a page itself lets one drag is dragged with events from a script. The mouse would start a real drag on the screen of the user.
- One tab does one thing after the other; different tabs do not wait for each other. Answering a dialog, closing, selecting and moving a tab wait for nobody, because the work that has the turn may wait for them. Waiting, the console and the network take no turn either, but they count as work: the sign stays, the tab stays awake, and Stop ends them.
- A tab that was never shown has no page and no size. It gets both without being selected (`openBehind`, `giveSize`). A tab that sleeps or is frozen is woken before each command.
- The first command in a page waits up to 15 seconds until it is loaded. After that the page is used as far as it is there, and later commands do not wait for the same document again.
- What a page opens stays behind if an agent uses the page and the user does not look at it: a new tab is not selected, although the engine puts it in front, and a new window comes behind the one in use and without the keyboard (`isUsedBehind`, `staysBehind`). The agent finds both in the list of tabs.
- A tab counts as used until two minutes after the last command. That long it has its sign, does not go to sleep, and its dialogs wait for the agent although no window shows them. After that such a dialog gets a no, so that the page goes on.
- "Stop AI in this tab" ends what runs there. Every later command for this tab gets `stoppedByUser` until the user allows it again in the same menu, also one to close its window. A tab that is closed and brought back is free again.
- A page an agent works in acts as if it were in front. The engine ends that by itself 30 seconds after the last command, also after Stop and when AI control goes off (`kAutomationIdleLimit` in the patch for background automation, test `EndsAfterThirtySecondsWithoutACommand`).

## Limits

- A window that a page opens with `noopener` does not say which page opened it. The engine names another tab of the profile then, so such a window may come to the front.
- A tab that moves to another window is shown there, and its page loads again, as when the user drags it. A pinned tab stays in its window.
- A favorite shows no sign on its tile.
- Frames of another site are named as such in the snapshot, but their content is not listed. A click on a point should reach them; this is still to be tried on a real window.
- Whether a tab that was never shown answers with a size is still to be tried on a real window.
