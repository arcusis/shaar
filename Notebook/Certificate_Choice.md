# The choice of a certificate when a site asks who you are

Some company, bank and government sites ask for a certificate of the person. Chromium lists the certificates of the keychain in a dialog. Through engine 71 that dialog opens in Chromium's own window, which Shaar keeps hidden, so nobody sees it and the page waits. Without a certificate for the site there is no question and the page loads.

## Engine change (patch 0213, layer `payments/`)

- The dialog opens over the page in Shaar's window, in the same way as a payment sheet: `shaar::payments::ShowDialog()`. See [[Web_Payments]].
- Its text names the whole host and port that ask. A long name goes on in the next line and is never shortened.
- A page in the background does not ask over another tab. Its question waits until the tab is on the screen, and hides again with it. The same holds while the app is hidden or its window is in the Dock.
- The page of a new window counts as visible up to two seconds before the window is on the screen. The question looks again every quarter of a second until the window is there.
- Cancel continues without a certificate, as in Chromium. The site then decides what it shows. Chromium remembers the answer for this site until the app quits.
- When the page or the tab goes, or the site no longer waits, the request ends. That gives no answer for other tabs that ask for the same site.
- Show Certificate opens the panel of macOS over the dialog. macOS can also ask whether Shaar may use the key, and it keeps that answer in the keychain.
- A private window asks in the same way. Its answer is kept in the network session of that window only and goes with it.
- A tab without the local network does not ask, and the request ends. See [[Tabs_Without_Local_Network]].

Read in the source and compiled, not seen in a running engine. `certificate_choice` in [[Real_Window_Tests]] shows the fault and has to pass with this patch. Source checks: `Tests/ShaarEngineSourceBuildTests/test_certificate_choice_patch.py`.
