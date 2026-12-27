# Hebrew localization

The BrowserCore and Chromium Bridge catalogs define translations for their respective tables. English is the source and fallback language. Hebrew plural forms use native `one`, `two`, and `other` categories; placeholders stay typed and positional.

The first Space of a new user and its profile are named in the launch language when the session is created (`BrowserSession.newUser`). Existing saved names remain user data and are never rewritten after language changes. Shaar is the product name. The data directory retains `Arcusis Browser` for compatibility.

Run `.venv/bin/python scripts/check-localization.py` to validate the catalogs directly: every key needs a Hebrew translation with matching typed placeholders and native plural categories, and source references must resolve. A Hebrew text whose first letter is Latin, such as one that starts with "Shaar" or "macOS", needs `\u200F` in front.

SwiftUI takes the direction of a text from its first letter, so without the mark the full stop and the word order are wrong ([#4400](https://github.com/arcusis/shaar/issues/4400)). The check reads no earlier inventory. Export a translator inventory with `.venv/bin/python scripts/check-localization.py --write-inventory`; the output is `build/Localization/Hebrew_String_Inventory.csv`, under the ignored build directory.

An optional path after `--write-inventory` selects another destination, but it cannot be a symlink. Generated inventories must not be committed; the old Notebook destination is also ignored to prevent accidental reintroduction. Run offscreen language captures with `python3 scripts/test-localization.py`; runner starts isolated English and Hebrew test children.

The General settings language picker takes effect after restart. System Default follows macOS per-app language preferences. An explicit English or Hebrew choice stores an `AppleLanguages` override in Shaar’s own defaults domain so native frameworks see it at process startup. System Default removes that owned override and restores any previous macOS per-app language preference; global macOS language preferences are unchanged.

The restart prompt saves all normal windows and tabs before shutting down Chromium and replacing the process after releasing the workspace lock. That launch bypasses “start fresh” once without changing the saved startup preference. A failed save keeps Shaar open; a cancelled engine quit cancels the pending relaunch. Chromium receives the same launch language and corresponding `Accept-Language` selection. Hebrew dates and byte counts use an explicit Hebrew locale; existing English regional formatting is retained.

The SwiftPM build-tool plugin compiles the Core, Bridge, Shell, Settings, Panels, Inspector, InspectorDetails, and InspectorTools catalogs with Apple's `xcstringstool`. App packaging also compiles localized permission descriptions from `Resources/Localizations/InfoPlist.xcstrings`. Compiled resources live in the BrowserCore package bundle and app `en.lproj` / `he.lproj` directories. The compiler can omit English identity values; English source keys remain valid fallbacks.

See [[Hebrew_Glossary]] for approved terms. The exported inventory contains source locations, catalog keys, translations, and retained-value dispositions. Fast gates generate it once per run and publish it as `hebrew-string-inventory-<run>-<attempt>` in Source checks artifacts, retained for 30 days. Translators can download that artifact without building the app.

Catalog values are authoritative. Inventory source locations are explicitly marked lexical occurrences; they are navigation aids rather than proof that every occurrence binds to that table. Source-reference checks cover direct keys, ternary branches, computed filter titles, native menu titles, and known error helpers, while ignoring commented-out example calls. Brands, user names, URLs, internal service metadata, and diagnostic text have different ownership from interface translations.

## Captures and fixtures

Build tests with `swift build --build-tests --jobs 1` before running the capture script. It requires named captures in each language of the sidebar, Command-T, every Settings section, onboarding, site controls, the mini player, picture-in-picture, the private start page and the Inspector, in light and dark appearances. Hidden windows render at fixed 1x scale with animations disabled.

Pixel bounds assert Command-T stays within the page card, hidden sidebars clear the page, and pagers/toggles occupy their expected physical positions. Inspector captures seed each selected panel independently so component, accessibility, and asset screens show validated content. Separate geometry tests cover swipe, split, drag exclusions, and favorite ordering.

Keyboard glyph groups retain LTR order inside Hebrew descriptions. Private start-page captures also assert that cached SwiftUI content does not retain the private store; localized private HTTP warnings preserve the same weak bindings and explicit consent actions. Captures and assertions do not exercise physical pointer interaction or capture the desktop.

The staged [[CI_Pipeline]] validates catalogs and exports the inventory in fast gates. Ordinary unit runs render the key screens in their resolved launch language so interface paths participate in coverage. The localization stage follows the unit build, runs isolated English/Hebrew captures and the native language fixture, and publishes command logs/JUnit plus authored screenshots and receipts.

Both shipping and `CI required` depend on localization success. `CI required` also retains the independent headless Inspector renderer-contract job. Evidence artifacts use `ci-localization-<run>-<attempt>` and `ci-localization-extra-<run>-<attempt>` names. Pure locale-evidence tests reject malformed receipts, mismatched navigator/document language and direction, and internal Chromium UI metadata from the wrong language. Instrumented standalone captures keep LLVM profiles under `build/Verification/localization-profiles` rather than the checkout root.

The app itself is left to right in every language, so AppKit does not mirror anything by itself. Questions in the form of macOS come from `NSAlert.question` (`MacOSQuestion.swift`). In Hebrew it lays the alert out and then mirrors it: macOS 26 puts symbol and texts at the left edge, macOS 27 centers them, and both put Cancel at the left, in whatever order the buttons are added. A second `layout()` would undo it. The texts of an alert carry their own alignment in their paragraph style, which wins over `alignment` of the field, so the text itself is changed.

SwiftUI already mirrors horizontal offsets with layout direction. Sidebar, pager, and toggle offsets stay in logical coordinates. Physical pointer deltas and AppKit frame calculations require explicit conversion.

`python3 scripts/localization-fixture.py` uses marked temporary profiles and loopback HTTP. Ten scenarios cover first launch and restart in each language, English-to-Hebrew and Hebrew-to-English changes on an existing profile, an explicit English choice over a Hebrew macOS per-app preference, and returning to System Default.

An isolated app bundle with a unique defaults domain persists choices through the same setter used by the picker; engine launches receive no language-selection arguments. Both profiles are checked. Unit tests cover saving/restoring multiple windows, refusing restart when workspace saves fail, missing and non-executable relaunch paths (including Unicode paths), and persistence through the public language setter without changing the cached launch language.

A hidden Settings window captures the pending restart prompt without activation. Verification dispatch tests enforce the isolated fixture bundle identifier and reject missing or unsupported language arguments. Evidence records observed request `Accept-Language`, navigator language, and internal `chrome://version` language/direction. Both test runners restrict child environments. Build or source checks alone do not establish engine runtime acceptance.

Delayed engine refreshes are skipped while Quit is in progress, so nothing new reaches a profile that Chromium is closing ([#2787](https://github.com/arcusis/shaar/issues/2787)). Restored tabs first show the previous scenario's page, so the probe waits for the document at the current scenario's URL before reading its language.

Inspector translations stay at native presentation boundaries. Persisted simulation values, DOM selectors, CSS declarations, component names, renderer JSON, and diagnostic archive keys remain data. Copy actions receive original data without adding or stripping bidirectional control characters; code and editing fields use LTR display direction inside Hebrew chrome. Known shipped renderer status/error descriptions are translated without rewriting renderer protocols or unknown page-owned messages.

The baseline fixture's viewport checks (`NativeHostProbe.viewportSample`) expect the sidebar on the leading edge, on the right in Hebrew (#3911). Errors of the bridge are compared through `ARCBridgeLocalizedString`, because the bridge localizes them into the launch language.
