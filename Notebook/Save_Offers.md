# Save offers

Chromium's password manager and Autofill still detect submitted forms. Patch `0066` (with `0115`, `0116`, `0162` and `0184`) replaces Chromium's own bubbles under `--shaar-embedder`: each offer goes to `shaar::save_prompts::OfferSavePrompt` in the layer (`layer/chrome/browser/shaar/save_prompts/`), which emits a `SHAAR_EVENT_SAVE_PROMPT` `savePromptRequested` event. The bridge (`ChromiumShaarBackend.mm`) checks the envelope and tab ownership, and `BrowserEngine.requestSavePrompt` decides whether the window shows its native save panel or ends the offer with `ignore`.

## Which offers a window shows

`BrowserEngine.savePromptKinds` lists the kinds a window shows; every other offer is answered `ignore` and recorded in `declinedSavePromptKind` and `declinedSavePromptCount`. The engine reads it from a provider closure each time an offer arrives, so a Settings change applies to the next offer in windows that are already open, with no relaunch.

| Window | Kinds shown |
| --- | --- |
| Browser windows (`NativeBrowserHost`) | `SavePromptPreferences.browserWindowKinds()`: card and address while the setting is on, none when it is off |
| Mini windows (`MiniBrowserController`) | same as browser windows |
| Profile account sign-in windows and their popups | none |
| Private windows | none: the layer refuses offers for off-the-record profiles and private sessions, and a private window's store rejects any request |

## Setting

Settings > Privacy & Security > Autofill > "Offer to save cards and addresses" (`SavePromptPreferences.cardsAndAddressesKey`, `settingsOfferToSaveCardsAndAddresses` in `UserDefaults`, shown with `@AppStorage` like the sleeping-tabs switches). It is app-wide, not per profile, and on by default for new and existing users: a missing key reads as on. Turning it off makes browser and mini windows decline card and address offers too. The setting never adds passwords; the footer says passwords are left to the user's password manager, such as Bitwarden. Private windows are not affected.

Since 0.3.0 browser windows decline password offers, so password managers such as Bitwarden and Apple Passwords are the only ones offering to save a login (#3765). The 0.3.0 change used a single flag that also declined card and address offers; #3899 narrowed it to passwords.

## Decisions and Chromium strikes

The panel's "Not now" sends `dismiss`, which Chromium treats as the user declining. Chromium counts each declined address offer as a strike for the site's host; after three, `AutofillProfileSaveStrikeDatabase` blocks new address offers there for 180 days. An offer the user never answered ends with `ignore` instead (#3907): the window does not show that kind (the setting is off, or a password), the window closes, the page or selected tab changes, the requesting tab closes, or the request cannot be bound to the page. `SavePromptRequest.decision(_:matchesSession:)` also turns a stale answer into `ignore`.

ABI minor 22 adds `ignore` to `SHAAR_OP_SAVE_PROMPT_DECIDE`. The layer maps it to decision 4 for cards and addresses. Engine patch `0184`, which ships together with the engine 64 pin, makes the card and address hooks pass decision 4 to Chromium as `kIgnored`, so an address offer records no strike; the hooks from patch `0066` alone treat it as a decline. For a local card, Chromium 157 counts an ignored offer like a declined one, but the card hook does not read `show_prompt`, so card strikes never hide the offer; for a CVC-only save, `kIgnored` adds one strike where `kDeclined` blocked the feature. Password offers treat `ignore` as `dismiss`, so they keep Chromium's "Not now" path. The engine's own endings (a private window, invalid input, no selected tab, the two-minute expiry, a replaced offer, a stale decision) use the same quiet decision. An engine before minor 22 rejects `ignore`, so the bridge sends it `dismiss` (`ShaarSavePromptDecision`), and `ARCChromiumRuntime.ignoredSaveOffersSupported` reports the difference. Strikes that earlier versions already recorded (0.3.0 to 0.3.2 declined every offer, and 0.3.3 declines with the setting off) stay until Chromium expires them; nothing clears them yet.

The pinned engine 63 reports minor 21, so production still sends `dismiss` until an engine with the minor 22 layer and patch `0184` is pinned. Build that engine from a tree with both; the address-strike scenario fails on an engine that has the layer without the patch.

## Verification

`scripts/test-shaar-save-prompt.py` (CI runner `save-prompt`; the strike rounds live in `ShaarSavePromptStrikeProbe.swift`, excluded from unit coverage) checks that a password offer reaches the window and is declined with no panel and no stored login, and that card and address offers show the panel for save and dismiss. With an engine at ABI minor 22 it also runs the address-strike scenario on one site: three address offers arrive with the setting off and end as `ignore`, the fourth still shows the panel, "Not now" on offers four to six records three strikes, and the seventh offer never appears. The receipt reports `addressStrikesRan`, the per-round results and `addressHookCount` (address offers that reached the engine hook). Older engines skip the scenario. The probe runs with a fresh `HOME`, so the setting is at its default (on) except where the strike scenario turns it off and back on. It passes `--enable-logging=stderr --log-level=0` to the engine through `SHAAR_ENGINE_TEST_SWITCHES` (patch `0079`), because switches on the app's own command line never reach Chromium; the receipt's `diagnosticStages` then lists the layer's `hook:*` and `offer:*` stages.

The `process_requirement.cc` error `-67030` in verification logs comes from Chromium's start-up code-signature metrics (`ProcessRequirement::GatherMetrics`) on the ad hoc signed bundle. It only records histograms and does not affect save offers.

Related: [[Engine_Test_Strategy]], [[Bitwarden_Compatibility]].
