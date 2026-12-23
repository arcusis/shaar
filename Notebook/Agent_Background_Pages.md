# AI agent pages in the background

An agent window opens behind the user's window and never takes focus. Chromium then treats its page as hidden and not focused: a click may never be handled, and a wheel event gets no answer because the page draws no frame. Patch `0199-shaar-devtools-background-automation.patch` adds two DevTools commands for this. Both are open to the automation capability only (see [[Engine_ABI_Conventions]]) and need ABI minor 30.

| ID | Command | Parameters |
| --- | --- | --- |
| 90 | `Emulation.setFocusEmulationEnabled` | `enabled` (boolean) |
| 91 | `DOM.getNodeForLocation` | `x`, `y` (integers) |

ABI minor 31 adds command 92, `Page.getLayoutMetrics`, without parameters. It gives the scroll position that command 91 needs.

## Focus emulation and the capture hold

- Chromium's own handler for command 90 also counts the page as captured, without a size and without keeping the Mac awake. A captured page draws frames. Shaar therefore adds no hold of its own. Switching on twice takes one hold.
- The capture count sits on top of the visibility that Shaar sets for a page. It never writes that visibility. While the hold lasts, the page counts as visible whatever the value is; when it ends, Chromium applies the last value again.
- The hold ends on `enabled: false`, when the automation session closes (tab closed, target gone, page no longer allowed), and after 30 seconds without an automation command. The last one covers an app that stops calling.
- The short-lived client for file uploads never takes or releases the hold.
- The page keeps its own view size.
- The patch does not touch sound. The app must mute agent tabs unless the user unmutes them, because media that pauses in a hidden page keeps playing here.

Read in the source, still to be measured with a built engine: frames in a minimized window, and with a sleeping display.

## Which element is at a point

- Command 91 answers with the element a click at that point would reach, so the app can refuse a click when something else covers the target.
- Its point is relative to the document. The point of `Input.dispatchMouseEvent` is relative to the viewport. The app must add the scroll position, `cssLayoutViewport.pageX` and `pageY` of command 92.
- For a frame of another site it answers with the frame element in the parent page.
- Its options are refused, because with them it could name an element that a click passes through, or an internal part of a control.
- The page can still change between the answer and the click.
