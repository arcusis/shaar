# Localhost Studio

Localhost Studio connects on-demand server discovery in Nativ to diagnostics for the selected development page.

## Discovery

[LocalhostPortRadar](../../Sources/ArcusisBrowser/LocalhostPortRadar.swift) probes IPv4 and IPv6 loopback when the launcher opens. It reuses results for four seconds and cancels pending discovery on dismissal. Only direct builds add process and workspace metadata for confirmed HTTP servers. Exact port matches take priority. The launcher can reuse an open tab or resolve a `:port` path without changing general address inference.

## Shared recording

[TabPanelLeaseCenter](../../Sources/ArcusisBrowser/TabPanelLeaseCenter.swift) keys each recording by tab, Profile and window. Inspector, agent recording and the localized error indicator share a single open request. Releasing the last subscription closes the recording, even if the open reply arrives late.

The center retains up to 300 recent console events for replay. A document change clears replay and pending events. Renderer loss invalidates matching leases. A dismissed indicator must stay dismissed for the current document.

`LocalhostStudioCoreTests` covers overlapping subscriptions, invalidation, delayed replies and error presentation. `LocalhostPortRadarTests` and `LocalhostRadarCoreTests` cover discovery and launcher behavior.

See [[Shaar_DevTools_Panel_Stream]], [[Agent_Page_Record]] and [[Next_Gen_F12_Workbench]].
