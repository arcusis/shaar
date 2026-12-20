# Extension installation and popup ownership

The profile-scoped extension menu lists installed extensions and hosts action popups in native popovers. Native installation consent displays the engine's requested permissions, extension ID/version, source site, and destination profile. The Unknown access warning text fixes its vertical size so SwiftUI does not compress it to a single line against the flexible permission list ([#3991](https://github.com/arcusis/shaar/issues/3991)). Switching profile/tab or navigating away cancels stale consent; popup views close on context changes and never enter saved tab lists. Unknown or unbound requests are denied. Extension side panels are not implemented.

Related: [[Bitwarden_Compatibility]], [[Native_Window_Ownership]].
