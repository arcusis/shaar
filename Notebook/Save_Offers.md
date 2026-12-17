# Save offers

Chromium's password manager and Autofill still detect submitted forms. Patch `0066` (with `0115`, `0116` and `0162`) replaces Chromium's own bubbles under `--shaar-embedder`: each offer goes to `shaar::save_prompts::OfferSavePrompt` in the layer (`layer/chrome/browser/shaar/save_prompts/`), which emits a `SHAAR_EVENT_SAVE_PROMPT` `savePromptRequested` event. The bridge (`ChromiumShaarBackend.mm`) checks the envelope and tab ownership, and `BrowserEngine.requestSavePrompt` decides whether the window shows its native save panel or answers `dismiss`.

## Which offers a window shows

`BrowserEngine.savePromptKinds` lists the kinds a window shows; every other offer is answered `dismiss` and recorded in `declinedSavePromptKind`. The engine reads it from a provider closure each time an offer arrives, so a Settings change applies to the next offer in windows that are already open, with no relaunch.

| Window | Kinds shown |
| --- | --- |
| Browser windows (`NativeBrowserHost`) | `SavePromptPreferences.browserWindowKinds()`: card and address while the setting is on, none when it is off |
| Mini windows (`MiniBrowserController`) | same as browser windows |
| Profile account sign-in windows and their popups | none |
| Private windows | none: the layer refuses offers for off-the-record profiles and private sessions, and a private window's store rejects any request |

## Setting

Settings > Privacy & Security > Autofill > "Offer to save cards and addresses" (`SavePromptPreferences.cardsAndAddressesKey`, `settingsOfferToSaveCardsAndAddresses` in `UserDefaults`, shown with `@AppStorage` like the sleeping-tabs switches). It is app-wide, not per profile, and on by default for new and existing users: a missing key reads as on. Turning it off makes browser and mini windows decline card and address offers too. The setting never adds passwords; the footer says passwords are left to the user's password manager, such as Bitwarden. Private windows are not affected.

Since 0.3.0 browser windows decline password offers, so password managers such as Bitwarden and Apple Passwords are the only ones offering to save a login (#3765). The 0.3.0 change used a single flag that also declined card and address offers; #3899 narrowed it to passwords.

## Verification

`scripts/test-shaar-save-prompt.py` (CI runner `save-prompt`) checks that a password offer reaches the window and is declined with no panel and no stored login, and that card and address offers show the panel for save and dismiss. The probe runs with a fresh `HOME`, so the setting is at its default (on). It passes `--enable-logging=stderr --log-level=0` to the engine through `SHAAR_ENGINE_TEST_SWITCHES` (patch `0079`), because switches on the app's own command line never reach Chromium; the receipt's `diagnosticStages` then lists the layer's `hook:*` and `offer:*` stages.

The `process_requirement.cc` error `-67030` in verification logs comes from Chromium's start-up code-signature metrics (`ProcessRequirement::GatherMetrics`) on the ad hoc signed bundle. It only records histograms and does not affect save offers.

Related: [[Engine_Test_Strategy]], [[Bitwarden_Compatibility]].
