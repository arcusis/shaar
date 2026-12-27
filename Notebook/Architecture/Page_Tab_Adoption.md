# Page tab adoption

Chromium creates a new `WebContents` for page-initiated `target=_blank` links and `window.open` calls. Patch `0047-shaar-tab-adoption.patch` keeps that WebContents in the opener's hidden window and emits a tab `opened` event. The bridge loads optional `shaar_tab_find`, registers the tab, and delivers the existing `onNewTab` callback. The verification harness (`scripts/test-tab-adoption-shipping.py` against `build/Shaar Verification.app`) verifies that trusted clicks on both controls create owned Shaar tabs at the destination origin while every window remains hidden.

The patch also hands `AdoptPageWebContents` the popup's window features (#3949, see [[Native_Window_Ownership]]). A Document Picture-in-Picture WebContents is never adopted: Chromium keeps it and opens its own floating window (#3947, see [[Automatic_Picture_In_Picture]]).

In a private window the same event goes to `onPrivateTabOpened`. The bridge checks the owner, the identity and the address before it claims the tab, because the engine closes every tab that is not claimed while the event is delivered. The page becomes a tab of that private window only. The model selects or attaches it on the next main-loop turn, after Chromium has finished inserting it.

Related: [[Native_Window_Ownership]], [[Renderer_Recovery]], [[Private_Browsing]].
