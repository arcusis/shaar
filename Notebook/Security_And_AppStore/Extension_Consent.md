# Extension installation and popup ownership

Each Profile’s extension menu lists its installed extensions and presents action popups in native popovers. Native installation consent displays the engine's requested permissions, extension ID/version, source site, and destination profile. The Unknown access warning text fixes its vertical size so SwiftUI does not compress it to a single line against the flexible permission list. Switching profile/tab or navigating away cancels stale consent; popup views close on context changes and never enter saved tab lists. Unknown or unbound requests are denied. Extension side panels are not implemented.

An install request that the bridge or the app cannot ask about is declined at once, logged with its reason, and shown as "Couldn't start the installation. Try again.". The bridge declines by profile and request ID, so this also works for a tab it does not know. A request that arrives while another sheet is open keeps waiting, and that sheet says so.

From ABI minor 30 on, the engine reports every install it ends on its own with an `installDeclined` event and the reason (see [[Engine_ABI_Conventions]]). The app then closes the question if it is still open, and shows the same notice in the tab's window only when the event says a click or key press came first, so a page cannot make notices appear on its own.

This includes an install that the user accepted and the engine then refuses, because the page or the folder changed or the folder does not load; the reply to the accepted request says only `installed:false`, and the app ignores it. A prompt without a regular tab is only logged.

Related: [[Bitwarden_Compatibility]], [[Native_Window_Ownership]].
