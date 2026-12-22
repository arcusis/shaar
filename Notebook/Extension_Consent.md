# Extension installation and popup ownership

The profile-scoped extension menu lists installed extensions and hosts action popups in native popovers. Native installation consent displays the engine's requested permissions, extension ID/version, source site, and destination profile. The Unknown access warning text fixes its vertical size so SwiftUI does not compress it to a single line against the flexible permission list ([#3991](https://github.com/arcusis/shaar/issues/3991)). Switching profile/tab or navigating away cancels stale consent; popup views close on context changes and never enter saved tab lists. Unknown or unbound requests are denied. Extension side panels are not implemented.

An install request that the bridge or the app cannot ask about is declined at once, logged with its reason, and shown as "Couldn't start the installation. Try again." ([#4085](https://github.com/arcusis/shaar/issues/4085)). The bridge declines by profile and request ID, so this also works for a tab it does not know. A request that arrives while another sheet is open keeps waiting, and that sheet says so. Requests the engine declines before it sends an event are still silent.

Related: [[Bitwarden_Compatibility]], [[Native_Window_Ownership]].
