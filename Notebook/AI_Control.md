# AI control

One switch in Settings lets every program of the same user work in the ordinary profiles and tabs of Shaar. There is no question for a program, a profile or a step. Private windows are never listed, and their ids are answered like ids that do not exist.

## Parts

| Part | Where |
| --- | --- |
| Commands and options, for the tool, MCP and the app alike | `Sources/ShaarAgentProtocol/AgentCommands.swift` |
| Socket: one line of JSON for a request, one for its answer | `AgentSocket.swift`, `AgentServer.swift` |
| The switch | `AgentControl.swift` |
| Which part does which command | `AgentService.swift` |
| Tabs, windows, dialogs, downloads | `AgentTabs.swift` |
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

## Limits

- Frames of another site are named as such in the snapshot, but their content is not listed. A click on a point should reach them; this is still to be tried on a real window.
- Whether a tab that was never shown answers with a size is still to be tried on a real window.
