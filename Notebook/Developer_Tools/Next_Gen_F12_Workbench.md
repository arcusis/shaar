# Next-generation F12 workbench

**0.3.7 design.** Keep three macOS 26 Liquid Glass surfaces coordinated around one target. The proposed split uses a tool selector, an inspection workspace and a contextual detail pane. F12 and Option-Command-I currently open docked Chromium DevTools. The native [[Shaar_Inspector]] has a separate lifecycle.

## Engine 73 contracts

The [public ABI](../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h) defines command IDs. [Command validation](../../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools.cc) enforces capabilities and parameter keys.

- Capability **1** is Inspector, **2** is Developer and **3** belongs to the DevTools panel. Automation uses **4** through `automationCall`. Never retry a rejected call at a broader capability.
- Developer overlay commands **66** (paint rectangles) and **67** (layout shifts) require a Boolean `result` parameter. **68** (FPS counter) requires `show`. Test both Boolean values and reject the opposite key.
- Multi-Viewport operations **1013–1018** are open, close, add, remove, action and frame, respectively. Validate exact presets with either orientation. Accept `iphone15Pro` 393×852, `ipad` 820×1180, `pixel8` 412×915, `desktop` 1280×800 and `desktop1440` 1440×900. Reject a mismatched name or a one-pixel deviation.

## Workbench acceptance

- Use Developer command **#39** (`Page.addScriptToEvaluateOnNewDocument`) for zero-proxy page mocks and the AI token streamer. Remove registrations at teardown. Test chunk order, cancellation and reload. Page-level mocks cannot establish native network interception.
- Scope the Storage and Service Worker (SW) Cockpit to the selected Profile and origin. Revalidate both before destructive actions.
- Bound the DVR Scrubber to a rolling 60 s. Discard prior-document state on navigation. Hydration Diff must compare the initial markup and hydrated DOM of the same document. Surface dropped events and incomplete captures.

See [[Localhost_Studio]], [[Shaar_DevTools_Frontend_Panel]] and [[Engine_74_Performance_And_PGO]].
