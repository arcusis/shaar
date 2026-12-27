# Client certificate selection

Enterprise, banking and government sites can request a client certificate. Chromium lists matching keychain certificates in a dialog normally attached to its hidden browser window. If none match, navigation continues without prompting.

## Presentation and lifetime

Patch 0213 routes the dialog through `shaar::payments::ShowDialog()` in the `payments/` layer. The same host presents [[Web_Payments]]. Show the full requesting host and port, wrapping long names without truncation.

- Present only over the requesting tab. Defer background requests and hide the dialog when the tab, window or app becomes hidden or minimized. A new window can count as visible two seconds before presentation. Retry every quarter second until the window appears.
- Cancel continues without a certificate. The server determines the response. Chromium retains the decision for that site until app exit. Private-window decisions expire with the private network session.
- End the request when its document or tab closes or the server stops waiting. Never answer another tab’s request implicitly.
- Show Certificate presents the macOS certificate panel. The OS can request access to the key separately and persist that decision in the keychain.
- Tabs restricted by [[Tabs_Without_Local_Network]] terminate the request without prompting.

The `certificate_choice` scenario covers presentation in [[Real_Window_Tests]]. Source checks live in `Tests/ShaarEngineSourceBuildTests/test_certificate_choice_patch.py`.
