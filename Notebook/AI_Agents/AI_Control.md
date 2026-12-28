# AI control through the CLI and MCP

AI control is a single Settings permission. Once enabled, any process running as the same user can operate regular Profiles and tabs without per-client, per-Profile or per-command approval. Private windows are excluded from enumeration. Requests for private identifiers return the same response as unknown identifiers.

## Implementation map

| Responsibility | Source |
| --- | --- |
| Shared CLI, MCP and app command definitions | `Sources/ShaarAgentProtocol/AgentCommands.swift` |
| Newline-delimited JSON requests and responses | `AgentSocket.swift`, `AgentServer.swift` |
| Permission and dispatch | `AgentControl.swift`, `AgentService.swift` |
| Tabs, windows, dialogs and downloads | `AgentTabs.swift` and `AgentTabs+….swift` |
| Bulk ordering, pins, closures and folders | `AgentTabs+Order.swift`, `BrowserStoreOrganizing.swift`, `SessionTabGroups.swift` |
| Favorites and Spaces | `AgentTabs+Spaces.swift`, `SessionChangeBehind.swift` |
| Activity indicator, Stop and page dialogs | `AgentTabUse.swift` |
| Snapshots, input, screenshots and waits | `AgentPages.swift`, `AgentPageInput.swift` |
| Scripts, console and network | `AgentPageTools.swift` |
| Pointer overlays | `AgentPointers.swift`, `AgentPointerLayer.swift` |
| `shaar` and `shaar mcp` | `Sources/ShaarCLI` |

Register each command once in `AgentCommands.swift` and implement its dispatch case. The definition drives help, validation and MCP tool generation.

## Connection and launch

The Unix socket resides in a user-only directory under the macOS user cache. Both endpoints verify peer identity with the OS. The socket has no web or network listener. Each command owns a connection and cancels work on disconnect.

- Without a listener, the CLI checks its associated app’s preference. Disabled control returns `switchedOff`. Otherwise the tool opens Shaar and waits for the socket, except for `shaar status`, which never launches it. macOS coalesces concurrent launches. During shutdown, `ShaarConnection` and `ShaarApp` retry every 15 seconds for up to one minute.
- `AgentControl.end` records the quit reason and `AgentStart` clears it on launch. If the user quits during agent activity, all clients receive an explanation and cannot reopen Shaar for ten minutes. Agent identity is optional. During an update, clients wait 45 seconds for relaunch to avoid starting the old binary. A language restart leaves no marker.
- `--opened-for-agent` uses `BackgroundStart` to suppress animation and sound, restore windows behind other applications and preserve keyboard focus. Incomplete onboarding resumes on the next interactive launch.

## Scheduling and cancellation

Tab operations serialize per tab and run independently across tabs. Dialog replies, close, selection and moves bypass the queue because the active operation may depend on them. Waits and console or network reads also bypass serialization while retaining the activity indicator, sleep prevention and Stop support.

`openBehind` and `giveSize` initialize an unseen tab without selecting it. Commands wake sleeping or frozen tabs. The first operation on a document waits up to 15 seconds for loading. Subsequent operations use available state without repeating the initial wait.

The activity indicator persists for two minutes after the last command. During this period the tab stays awake and hidden dialogs wait for the agent. Expired dialogs receive a negative response. A user-initiated tab close, window close or quit presents a pending leave prompt to the user.

“Stop AI in this tab” cancels active work and stops console and request recording through `onTakenBack`. Later commands, including window closure, return `stoppedByUser` until the user restores access from the same menu. Closing and restoring the tab resets this restriction.

A terminal event takes precedence over simultaneous completion. Return `stoppedByUser` for Stop, `switchedOff` for disabled control, `notRunning` on shutdown and `tabNotFound` for a console wait on a closed tab. The engine releases emulated focus after 30 seconds of inactivity, including after Stop or disablement (`kAutomationIdleLimit`, `EndsAfterThirtySecondsWithoutACommand`). Pending waits refresh the engine every 20 seconds. See [[Agent_Background_Pages]].

## Window and workspace ownership

- Background actions leave new tabs unselected even when Chromium initially selects them. New windows open behind the active window without taking focus (`isUsedBehind`, `staysBehind`). Both appear in the tab list. During fullscreen, macOS could switch to a new fullscreen Space. Keep agent windows offscreen but usable until exit, then order them behind the active window (`waitsForFullscreen`, `FullscreenEndObserver`).
- Never select or move a tab in a window displaying a user prompt. Validate all IDs, destinations and window prompts before bulk operations. Preserve the supplied order. A bulk reorder uses one command, session change and save.
- Cross-window moves close pages sequentially. If confirmation interrupts a move, report completed transfers so the caller can retry. `tab close` similarly reports remaining tabs. Shift-Command-T restores the last 25 closures per Space with position and folder. Recently Closed retains older entries.
- Apply changes to the latest sidebar state. Preserve collapsed folders, sleeping pages and the visible Space unless the selected tab moves, in which case selection follows it. Move paired Split View tabs together. New Spaces stay in the background. Deleting the visible Space changes selection (`SessionChangeBehind`). The same visibility rules apply to Favorites.

## Element identity and input

Accessibility references such as `e14` identify one element for the lifetime of a document. Never recycle stale references. Text fragments receive independent references because the tree omits ancestor interaction capabilities and scanning the full page is more expensive. Hit testing returns the enclosing element, so verify that it contains the referenced text.

- The current click path moves the pointer before hit testing to account for hover menus. Center an edge-obscured element once. Accept the target, a descendant or its label. Report an obstruction without clicking. Explicit coordinate clicks bypass element checks. See [[AI_Speed_And_Token_Economy]] for the proposed background exception.
- `fill` selects existing content before typing. Dates, colors and sliders use scripted values. `fill --append` moves the insertion point to the end and rejects controls without a caret. For `fill`, `choose`, `type` and `press`, compare tag, ID, name, type and value, then confirm the accessibility focus to disambiguate identical fields.
- Page-supported drags use scripted events to avoid starting a system drag. Always release pressed buttons on disconnect. Resolve upload symlinks through `realPlace` because the engine requires canonical paths.
- Read the target accessibility node before and after filling a known field. For delegated focus, verify that the active element belongs to the control. Fall back to the automation tree when Inspector cannot supply the node.
- Return immediately available state after each action. Include the updated element after `fill`, `type`, `choose`, `upload` and toggle or expansion clicks, the `focused` field, changed URL or title, load state and new tabs. Later asynchronous changes require a wait or snapshot.
- `screenshot --ref` scrolls the target into view and crops a viewport capture to avoid layout jumps.

## Pointer presentation

Shaar renders [agent pointers](../Assets/AI_Control/agent-pointers.png) as click-through overlays on visible tabs. They are absent from page state, engine output and agent screenshots. Reuse known click, drag and scroll coordinates. Resolve text-field positions concurrently with input. Convert page coordinates to the zoomed view and remove the overlay with the activity indicator.

Fullscreen pointers render above the page and below the exit hint. Remove them when selection changes or fullscreen exit begins (#4328). Each client keeps a consistent color across tabs. Flip its label at page edges.

## Client integration

A sandboxed terminal can return `EPERM` when opening the socket. Respond with `notAllowed` and identify available MCP tools. The MCP server runs separately. Keep server instructions short because clients may repeat them per tool and truncate long lists. Expose the guide through `shaar_guide` and test the combined size.

Connection requires an explicit Connect action for each client, including after updates or new installations. Detect clients by configuration directory, executable or application. For Claude Code require actual files because skill installation can create the directory independently.

Preserve user-owned empty configuration objects. The writer distinguishes its own containers by omitting whitespace after keys (for example, `"allow":[`). Disconnect removes generated containers, leaves newly created files as `{}` and preserves Cursor’s semantically significant empty allowlist.

Settings searches standard locations before requesting the login shell’s `PATH` once in the background with a five-second timeout (`pathOfShell`). `shaar setup` uses its inherited terminal environment to avoid interactive shell interference.

## Verification and limits

Unit tests substitute the engine. [[Real_Window_Tests]] covers `agent_tabs`, `agent_pages`, `agent_page_tools` and `agent_start`.

- A user reload of a background agent tab can route the leave prompt to the agent until the user selects or closes the tab.
- Cross-window moves reload and display the page at the destination. Pinned tabs retain their original window.
- WebKit tabs report `engine: webkit`. Opening, navigation, Back, Forward, Reload, listing, moving and closing work. Page inspection and input fail immediately. Only the window handles dialogs. See [[Protected_Video]].
- Favorite tiles expose Stop through their menu without an activity indicator.
- Snapshots identify cross-site frames but omit their contents. Coordinate clicks can reach them.
