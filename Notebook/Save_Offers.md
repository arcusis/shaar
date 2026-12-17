# Save offers

Chromium's password manager and Autofill still detect submitted forms. Patch `0066` (with `0115`, `0116` and `0162`) replaces Chromium's own bubbles under `--shaar-embedder`: each offer goes to `shaar::save_prompts::OfferSavePrompt` in the layer (`layer/chrome/browser/shaar/save_prompts/`), which emits a `SHAAR_EVENT_SAVE_PROMPT` `savePromptRequested` event. The bridge (`ChromiumShaarBackend.mm`) checks the envelope and tab ownership, and `BrowserEngine.requestSavePrompt` decides whether the window shows its native save panel or answers `dismiss`.

## Which offers a window shows

`BrowserEngine.savePromptKinds` lists the kinds a window shows; every other offer is answered `dismiss` and recorded in `declinedSavePromptKind`.

| Window | Kinds shown |
| --- | --- |
| Browser windows (`NativeBrowserHost`) | `SavePromptRequest.Kind.browserWindowOffers`: card and address |
| Mini windows (`MiniBrowserController`) | `SavePromptRequest.Kind.browserWindowOffers`: card and address |
| Profile account sign-in windows and their popups | none |

Since 0.3.0 browser windows decline password offers, so password managers such as Bitwarden and Apple Passwords are the only ones offering to save a login (#3765). The 0.3.0 change used a single flag that also declined card and address offers; #3899 narrowed it to passwords.

## Verification

`scripts/test-shaar-save-prompt.py` (CI runner `save-prompt`) checks that a password offer reaches the window and is declined with no panel and no stored login, and that card and address offers show the panel for save and dismiss. It passes `--enable-logging=stderr --log-level=0` to the engine through `SHAAR_ENGINE_TEST_SWITCHES` (patch `0079`), because switches on the app's own command line never reach Chromium; the receipt's `diagnosticStages` then lists the layer's `hook:*` and `offer:*` stages.

The `process_requirement.cc` error `-67030` in verification logs comes from Chromium's start-up code-signature metrics (`ProcessRequirement::GatherMetrics`) on the ad hoc signed bundle. It only records histograms and does not affect save offers.

Related: [[Engine_Test_Strategy]], [[Bitwarden_Compatibility]].
