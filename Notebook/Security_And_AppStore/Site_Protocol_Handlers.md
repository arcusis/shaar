# Site protocol handlers

Sites request permission to handle schemes such as `web+name` or `mailto` through `navigator.registerProtocolHandler`. The request uses Shaar's website permission sheet. After Allow, links with that scheme open the site's handler URL in the tab.

The handler applies only inside Shaar. Patch 0183 keeps Chromium from making Shaar the macOS default app for the scheme, and from dropping the handler when another app is the default. Before the patch, Chromium called LaunchServices on Allow and cleared the handler when the default-app check failed (CI runners, and any Mac where another app owned the scheme). The link then went to the external-app path, which drops a scheme that no app can open.

A profile from an earlier engine can hold a handler without its `default` flag. When the registry loads, the first saved handler of a scheme without a default becomes the default again. Deny removes a handler and adds it to the ignored list, so a refused handler is never restored.

The website-permission probe follows a `web+shaarparity` link and reports each persisted handler with its `default` flag. `default: false` means the grant was kept but links no longer use it.

Related: [[External_App_Consent]], [[Media_Consent]].
