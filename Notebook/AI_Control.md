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
| Moving, pinning and closing many tabs, folders | `AgentTabs+Order.swift`, `BrowserStoreOrganizing.swift`, `SessionTabGroups.swift` |
| Favorites and Spaces | `AgentTabs+Spaces.swift`, `SessionChangeBehind.swift` |
| Sign on a tab, Stop, dialogs of a page | `AgentTabUse.swift` |
| Snapshot, mouse, keys, pictures, waiting | `AgentPages.swift` and `AgentPageInput.swift` |
| Scripts, console, network | `AgentPageTools.swift` |
| Pointer over the page | `AgentPointers.swift`, `AgentPointerLayer.swift` |
| Tool `shaar` and `shaar mcp` | `Sources/ShaarCLI` |

A new command is one entry in `AgentCommands.swift` and one case in the part that does it. Help, checks and the MCP tool come from the entry.

## Decisions

- The socket is in the cache folder that macOS gives each user, in a folder only this user can open. Both ends also ask the system for the user at the other end. No web page and nothing from the network can reach it.
- If nobody listens, the tool reads the switch from the settings of the app it belongs to. Off gives `switchedOff`, and nothing starts. On opens the app and waits for the socket; only `shaar status` never does. macOS starts one copy, however many ask. A Shaar that is just quitting does not open again, so the tool asks macOS again every 15 seconds and gives up after a minute (`ShaarConnection`, `ShaarApp`).
- Shaar leaves a note in its settings when it quits, and takes it away when it runs again (`AgentControl.end`, `AgentStart`). If the user quit it while an agent worked in a tab, no command opens it for ten minutes, and the answer says why. This holds for every agent, because an agent need not say its name. If an update is installed, the tool waits 45 seconds for Shaar to come back before it opens anything, because it could start the old version. A restart for another language leaves no note.
- A start for an agent has the argument `--opened-for-agent`: no animation, no sound, and the windows of the last session come behind those of the other programs without the keyboard (`BackgroundStart`). A setup that the user never finished waits for the next start by the user.
- Each command is a connection of its own. If the caller hangs up, the work for it stops.
- A name such as `e14` belongs to one element until the document changes and is never given to another one. A click on an old name fails and does not hit something else.
- Every text has a name of its own, also a part of a sentence. The accessibility tree does not say whether an element around it can be clicked or dragged, and reading the whole page for that would cost more than the names. The engine finds the place of a text by its number, but at a point it only names the element around it, so a click on a text checks that this element holds the text.
- Texts and names come from the accessibility tree of the engine ([[Agent_Background_Pages]] has the rest of the engine side).
- Filling selects the content of the field and types over it. Dates, colors and sliders get their value from a script.
- What a page itself lets one drag is dragged with events from a script. The mouse would start a real drag on the screen of the user.
- One tab does one thing after the other; different tabs do not wait for each other. Answering a dialog, closing, selecting and moving a tab wait for nobody, because the work that has the turn may wait for them. Waiting, the console and the network take no turn either, but they count as work: the sign stays, the tab stays awake, and Stop ends them.
- A tab that was never shown has no page and no size. It gets both without being selected (`openBehind`, `giveSize`). A tab that sleeps or is frozen is woken before each command.
- The first command in a page waits up to 15 seconds until it is loaded. After that the page is used as far as it is there, and later commands do not wait for the same document again.
- What a page opens stays behind if an agent uses the page and the user does not look at it: a new tab is not selected, although the engine puts it in front, and a new window comes behind the one in use and without the keyboard (`isUsedBehind`, `staysBehind`). The agent finds both in the list of tabs.
- While the user works in a fullscreen window, a new window of an agent does not come on the screen at all, because macOS would make it a fullscreen window too and go there. The agent works in it all the same. It comes behind when the user has left fullscreen (`waitsForFullscreen`, `FullscreenEndObserver`).
- A tab counts as used until two minutes after the last command. That long it has its sign, does not go to sleep, and its dialogs wait for the agent although no window shows them. After that such a dialog gets a no, so that the page goes on. The question whether to leave such a page waits for the agent too, unless the user closes the tab or its window or quits: then the user sees it.
- "Stop AI in this tab" ends what runs there. Every later command for this tab gets `stoppedByUser` until the user allows it again in the same menu, also one to close its window. A tab that is closed and brought back is free again.
- What ends a command is what its answer names, also if the command was done in the same moment: `stoppedByUser`, `switchedOff`, `notRunning` when Shaar quits, and `tabNotFound` for a tab that closes while somebody waits for its console.
- A page an agent works in acts as if it were in front. The engine ends that by itself 30 seconds after the last command, also after Stop and when AI control goes off (`kAutomationIdleLimit` in the patch for background automation, test `EndsAfterThirtySecondsWithoutACommand`). It knows nothing of an agent that only waits, so the app tells it again every 20 seconds for as long as the wait lasts.
- Stop also ends the recording of the console and the requests of the tab (`onTakenBack`).
- Nothing takes away a question that the user looks at: while a window shows one, no agent selects or moves a tab there.
- Many tabs move with one command, one change of the session and one save, so that sorting hundreds of them needs no hundreds of calls. Before anything moves, every window is looked at: if an id is wrong, a window shows a question or a tab cannot go there, nothing changes. The model lists the ids in the order it wants. Tabs go to another window one after the other, because each page has to end first. If one asks whether to leave it, the answer names the tabs that are there already, and the same command can be given again. In the same way `tab close` names the tabs that are still open.
- What an agent closes comes back like what the user closed: Shift-Command-T brings the last 25 of a Space back to their place and folder, and Recently Closed has the older ones.
- What an agent sorts does not open a closed folder, wake a page or change the Space on the screen, unless it moves the tab that the user looks at: then the user goes with it, as when they drag it. Two tabs of a Split View stay together if both move. The same holds for favorites and Spaces: a new Space is not shown, and only the Space on the screen gives way when it is deleted (`SessionChangeBehind`).
- Each change starts from what the sidebar shows in that moment, so nothing that the user did meanwhile is undone.
- The pointer of an agent is a view of Shaar over the page, in a tab that is on the screen. The page, the engine and the pictures that agents take know nothing of it, and a click of the user goes through it. The agent never waits for it: clicks, drags and scrolling use the place that is known already, and only for a field that gets text its place is asked for, beside the command. The points are those of the page, so the layer converts them to the size of the view when the page is zoomed. It goes away with the sign of the tab. A page in fullscreen has a window of its own, and no pointer is drawn there (#4328). Each program has its own shade, the same in every tab, and its name goes to the other side of the arrow where the page ends ([picture](Assets/AI_Control/agent-pointers.png)).
- A click on an element presses nothing if something else covers it, such as a cookie banner, and says what lies there. It counts as the element if the point is on something inside it or on its label. The mouse goes there before the look, because a menu can open under it, and an element under a bar at the edge is brought to the middle once. A click on a point always happens.
- The answer to a step says what is known at once, so that an agent needs no snapshot after each: the line of the element after `fill`, `type`, `choose`, `upload` and a click that ticks or opens something, the field that the page gave the focus to (`focused`), the address and title if they changed, that the page loads, and the tabs it opened. Nothing is waited for. What a page does later is not in there.
- `screenshot --ref` scrolls to the element and cuts it out of a picture of what the page shows. If the engine drew only that part, the page would jump. `fill --append` puts the text cursor at the end of the field and types. A field without a text cursor, such as one for a date, refuses it.
- `fill`, `choose`, `type` and `press` compare the element with the focus to the one that was named, because some pages move the focus on. Scripts do not know the numbers of the engine, so tag, id, name, type and value are compared, and then the element with the focus in the accessibility tree, because two fields can look the same.
- A pressed mouse button is always released, also when the agent hangs up.
- Codex keeps commands in a terminal away from the socket with its sandbox (`EPERM`). The tool answers `notAllowed` then and names the tools over MCP. There is no way around the sandbox. An MCP server runs outside of it.
- Codex repeats the instructions of an MCP server with every tool, and cuts off a list of tools that is too long. So the instructions are a few sentences, and the guide is a tool of its own, `shaar_guide`. A test holds the size of both together.
- An entry in the settings of another program is written without a space after its name (`"allow":[`). So the objects and lists that Shaar made can be told from empty ones of the user and go away with the entry. A file that was not there before stays as `{}`. The list of allowed tools of Cursor stays when it is empty, because an empty one means something there.
- Shaar connects no AI program by itself, also not after an update or when one is installed later. The user presses Connect for each.
- Settings lists a program if its folder for settings, its command or its app is there, so also one that was never started. For Claude Code only its files count, because the skill makes the folder as well.
- An app does not know the folders that the shell of the user knows, so Connect in Settings first looks in the usual ones. Only if the program is in none of them, it asks the login shell once for its `PATH`, in the background and for at most five seconds (`pathOfShell`). `shaar setup` does not: an interactive shell would take the terminal away from it, and it has the `PATH` of that terminal anyway.

## Real windows

The unit tests use a stand-in for the engine. The scenarios `agent_tabs`, `agent_pages` and `agent_page_tools` ask the real one, see [[Real_Window_Tests]]. In run 51247540126 reading, filling, clicking and pictures worked in the tab in front and in a tab that was never shown, also with larger letters, under bars and in frames. In run 51261618666 dragging worked too. Uploading did not: the engine takes only the real path of a file, and the folder for temporary files lies behind a link. The app gives the real path now (`realPlace`), and in run 51279552374 a file and a link to one were uploaded.

## Limits

- Whether the engine itself brings Shaar to the front in a start for an agent is not known yet. The scenario `agent_start` shows it.
- If the user reloads a tab behind that an agent uses, and the page asks whether to leave it, the question goes to the agent. The user sees it once they choose or close the tab.
- A window that a page opens with `noopener` does not say which page opened it. The engine names another tab of the profile then, so such a window may come to the front.
- A tab that moves to another window is shown there, and its page loads again, as when the user drags it. A pinned tab stays in its window.
- A page in the macOS web engine ([[Protected_Video]]) cannot be read or used, and a command says so at once. Opening, going to an address, Back, Forward, Reload, listing, moving and closing work. Its tab has `engine: webkit` in the answers. Its dialogs go to the window only.
- A favorite shows no sign on its tile. Its menu has the item to stop AI there.
- Frames of another site are named as such in the snapshot, but their content is not listed. A click on a point reaches them.
