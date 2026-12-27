# Background page automation

An agent window must preserve the user’s focus. Chromium can classify its page as hidden and unfocused, preventing click dispatch or wheel acknowledgements when no frame renders. Historical patch `0199-shaar-devtools-background-automation.patch` introduced the automation commands now maintained in [shaar_devtools.cc](../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools.cc). See [[Engine_ABI_Conventions]].

| ID | Minimum ABI minor | Automation command | Parameters |
| --- | --- | --- | --- |
| 90 | 30 | `Emulation.setFocusEmulationEnabled` | Boolean `enabled` |
| 91 | 30 | `DOM.getNodeForLocation` | Integer `x` and `y` |
| 92 | 31 | `Page.getLayoutMetrics` | None |

## Capture lifetime

Command 90 uses Chromium’s capture hold to maintain frame production. Repeated enablement acquires one hold. It preserves the page’s view size, requires no separate Shaar hold and allows system sleep. The hold overrides effective visibility without changing the app’s stored visibility. Release restores the most recent value.

The hold ends on `enabled: false`, session closure (tab closure, target loss or revoked access) or 30 seconds without an automation command. Short-lived upload clients never modify the hold. Media can continue playing while captured. The app must mute agent tabs unless the user explicitly unmutes them.

## Hit testing

Command 91 resolves the element that would receive a click. Unlike viewport-relative `Input.dispatchMouseEvent`, it requires document coordinates. Add `cssLayoutViewport.pageX` and `pageY` from command 92. A cross-site frame resolves to its element in the parent document.

Reject optional parameters that could expose internal controls or elements transparent to clicks. The page can still change between hit testing and dispatch. See [[AI_Control]].
