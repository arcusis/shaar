# Site protocol handlers

A site can ask to handle a scheme with `navigator.registerProtocolHandler` (for example `web+name` or `mailto`). The request uses Shaar's website permission sheet. After Allow, links with that scheme open the site's handler URL in the tab.

The handler applies only inside Shaar. Patch 0183 keeps Chromium from making Shaar the macOS default app for the scheme, and from dropping the handler when another app is the default. Before the patch, Chromium called LaunchServices on Allow and cleared the handler when the default-app check failed (CI runners, and any Mac where another app owned the scheme). The link then went to the external-app path, which drops a scheme that no app can open.

Profiles that hit the bug on engine 62 or earlier still have the handler saved without its `default` flag, and allowing it again changes nothing because the site is already registered. From engine 63, when the registry loads, the first saved handler of a scheme that has no default becomes the default again and is saved that way. Refused handlers are not affected: Deny removes the handler and adds it to the ignored list, so it is never a saved handler. A scheme that already has a default keeps it.

The website-permission probe follows a `web+shaarparity` link and reports each persisted handler with its `default` flag. `default: false` means the grant was kept but links no longer use it.

Related: [[External_App_Consent]], [[Media_Consent]].
