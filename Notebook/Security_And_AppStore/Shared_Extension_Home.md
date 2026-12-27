# Shared extension home

A global extension spans all regular Profiles, Spaces and windows. Promotion is explicit: a Web Store install stays in the profile that installed it until the user chooses **Use in All Profiles** in Settings → Extensions, and **Use in Some Profiles…** asks and then returns it to profile scope. Unpacked extensions cannot be global. Demotion removes the catalog entry and the shared pin but uninstalls nothing: the acting profile keeps its copy with a profile pin, and other profiles keep unmanaged copies.

Global extensions have one browser-wide toolbar pin order, stored as the optional `pinned` list in `shared-extensions.json`; pinning or unpinning from any profile's toolbar updates every profile. Profile-only extensions keep per-profile pins in the browser preferences. A catalog written before global pins existed adopts every profile's pins for its global extensions once.

The extensions module (`SHAAR_MODULE_EXTENSIONS = 1300`) treats a promoted Web Store extension as one browser-wide *intent*. A browser-owned catalog records its ID and approved version. Each regular Chromium profile still gets its own installed instance. Reconcile the catalog when a profile opens, and retry failed profiles without repeating consent.

A missing instance is queued through Chromium's pending extension manager with the Web Store update URL and approved version. The response distinguishes installed, queued, and failed profiles; a queued update is not an installed extension. A profile switch changes only that profile's enable state. Spaces inherit the profile's state. Private sessions do not own installs and require their existing explicit extension access grant.

Keep package identity, updates, permissions, and install policy in Chromium's extension service. Do not share an extension directory, `Profile`, or cookies across profiles. Each profile keeps its own installed instance, enable flag, incognito grant and non-extension site data. A shared extension context cannot directly run content scripts in tabs belonging to another Chromium profile.

## The page in Settings

Settings → Extensions is a list with details beside it (`SettingsExtensionsPane`, `InstalledExtensionDetails`). `InstalledExtension.list` joins the copies of all profiles into one row for each extension, so nobody has to choose a profile before a switch. The profile's own `ExtensionManagerModel` answers whether a copy is on; the shared rows only explain why a profile has no copy (removed, installing, failed). The page holds the models of all profiles, because their cache is weak.

The Extensions button opens `ExtensionGrid`: large icons, first the pinned ones without room in the toolbar, last the ones that are off. Everything except opening is in the menu of an icon, which a right click, Control-Return and VoiceOver open. A press on an extension that is off opens the menu too.

The app says "in all profiles" and never "global". The code keeps the word.

## Removing a global extension

Removing one copy never silently ends a shared extension. Two explicit actions exist in Settings → Extensions, behind the **Remove…** button of an extension:

- **Remove from** one profile uninstalls the copy in that profile and records a per-profile *opt-out* in `shared-extensions.json` (`optOuts`: extension ID to profile IDs, absent in older files). `ShaarExtensionHome.reconcileDetails` and the install fan-out skip opted-out profiles, so the extension is not installed there again after a restart, a profile reopen or Sync All Profiles. It stays global for every other profile and keeps its shared pin and storage. The details of the extension show the profile as *Removed* with **Add Back**, which clears the opt-out and installs it again. If the uninstall fails the opt-out is rolled back.
- **Remove from All Profiles** removes the extension from the catalog first (the same engine demote, which copies shared storage out and drops the ID, so reconcile cannot bring it back mid-removal), then uninstalls every copy and deletes its data. A copy that cannot be removed stays as a profile-only extension and the UI says so. Use in Some Profiles still exists for keeping every copy.

Demote and Remove from All Profiles forget the opt-outs of that ID, so a later promotion starts clean. Opt-outs for IDs outside the catalog or unreadable profile IDs are dropped on load.

Reconcile cost: `SharedExtensionSettingsModel.reconcile(profileID:)` refreshes only that profile (`refresh(profileID:)`) and rebuilds the rows from the other profiles' last list; only `reload()` lists every profile. Each list carries a per-profile ticket so a slow older answer cannot replace a newer one.

The switch of one extension in one profile also lists only that profile again (`setEnabled`), not all of them.

## Shared storage for global extensions

Signing in once must work in every regular profile, Space and window. The storage contract is therefore split by scope:

- **Global IDs only** share storage. For an ID in the global set, `chrome.storage.local` and `chrome.storage.sync` in every regular profile read and write one value store under `<user-data-dir>/Shaar Global Extensions/<extension-id>/{local,sync}`, with the same per-area quotas and the `unlimitedStorage` handling the per-profile stores have. `chrome.storage.session` is one process-wide in-memory store. A write in one profile fires `storage.onChanged` in the extension instances of every other loaded regular profile that has the extension enabled.
- **Everything else stays isolated.** A profile-only extension, and every non-global ID, keeps its own per-profile `chrome.storage.*`. The probe asserts this for profile-only extensions.
- **Private sessions never use the shared store.** An off-the-record caller is routed to the profile's own storage, so a private session neither reads nor writes global extension data.
- **Managed storage, cookies, IndexedDB, extension-page `localStorage` and the extension directory are not shared.** Only the three `chrome.storage` areas above are.

The app tells the engine the global ID set through `SHAAR_OP_EXTENSION_GLOBAL_SET` (808, ABI minor 20; see [[Engine_Layer]]). `SharedExtensionSettingsModel` sends a `sync` with the catalog IDs once per session from the first reconcile (retrying after a failure), a `promote` before installing in other profiles, and a `demote` before removing the catalog entry; promote, demote and the startup sync run one at a time so each reads the catalog after the previous finished.

The engine also persists the set in `<user-data-dir>/Shaar Global Extensions/global-extensions.json`, so storage is routed correctly before the app's first call. An engine older than ABI minor 20 answers `SHAAR_UNSUPPORTED_CAPABILITY`; the app treats that as nothing to move and carries on with per-profile storage.

Data moves only on explicit choices:

- **Promote** seeds the shared store from the acting profile's existing local, sync and session storage, unless the shared store already holds data (it never overwrites a non-empty shared store), then adds the ID. Other profiles' own pre-promotion storage is not merged; after promotion they read the shared values.
- **Demote** copies the shared store into the own storage of every loaded regular profile that has the extension installed (the acting profile too when it has it; it need not), so each of them stays signed in. Only after every copy succeeded does the engine remove the ID from the global set, and it deletes the shared store only when every profile on disk is loaded (an unloaded profile may still hold a copy). If any copy fails, or a profile closes mid-demote, the ID stays global, the shared data stays and the catalog entry is kept, so no data is lost; the user can retry. Writes the extension makes while the copy runs still go to the shared store. A known profile that is not loaded keeps its pre-promotion storage and, once it loads, the shared data stays on disk unused.
- **Uninstalling** a global extension's copy in one profile never deletes shared data while another profile still has it. Shared data is deleted on demote, or when no profile has the extension installed. A profile that is not loaded might still hold a copy, so deletion waits until every profile on disk has been loaded.

Boundaries: an extension that keeps its sign-in state outside `chrome.storage` (for example in cookies, IndexedDB or `localStorage` of its own pages) still signs in per profile. Account sync of vault data does not establish a shared signed-in session. No arbitrary data is copied between profiles by the browser beyond the explicit promote and demote above.

The native installer is an asynchronous queue: it can fail later if policy, version, permissions, or network conditions change. Its pending state must remain visible in Settings until a profile list confirms installation. The catalog checks that at least one regular profile already has the exact version installed from the Web Store before it saves the shared intent.

The initial approval still needs an engine-issued Web Store request bound to its tab, page, profile, extension ID, version, and permissions. `NativeBrowserHost.run(frameworkURL:)` constructs `SharedExtensionSettingsModel` backed by `shared-extensions.json` and `ShaarRuntimeExtensionsTransport` (which ensures `runtime.loadProfileID(...)` completes before submitting operations), reconciles all profiles on startup, when existing profiles finish loading (`BrowserEngine.onProfileLoaded`), and when new profiles are created.

Only promotion adds catalog entries; new Web Store installs are not adopted automatically. On the engine side, see *Installing a missing copy* below.

## Installing a missing copy (#3794)

`ExtensionUpdater::CheckNow` cannot install an extension a profile does not have yet. A missing extension goes through the XML `ExtensionDownloader`, and ungoogled-chromium's `disable-webstore-urls.patch` deletes the loop in `ExtensionDownloader::DoStartAllPending` that starts its manifest fetches, so the pending install is queued and never downloaded. Patch 0182 ([[Extension_Updates]]) re-enables only `update_client`, which serves extensions that are already installed.

From engine 66, `shaar_shared_extension_install.cc` handles a missing copy itself. The pending entry (`AddFromSync`) is still added, so only a regular extension can land. The layer then requests `<Web Store update URL>?response=redirect&prodversion=<version>&acceptformat=crx3&x=id%3D<id>%26installsource%3Dondemand%26uc` with no cookies, saves it to a temp file and installs it without a prompt through a `CrxInstaller` marked as a gallery install.

`InstallCrx` requires the Web Store publisher proof and the expected ID. Each install observes its `Profile` and stops before the profile is destroyed: that cancels a running download and drops the install's `Profile` pointer. A `CrxInstaller` that already started holds a profile keep-alive until it finishes and stops on its own at profile shutdown; only its result is dropped. One install runs per extension and profile.

The engine reports the result as a `SHAAR_EVENT_EXTENSION` event with `kind` `installCompleted` or `installFailed` (`reason` `download` or `install`) and `source` `sharedHome`. The app moves that profile from *Installing…* to installed or *Install failed*; the next reconcile retries a failure. The app records the result as soon as the event arrives, and an install reply that arrives later (the engine can report a failure before its `queued` reply) does not put the profile back to *Installing…*. An installed but outdated copy still updates through `CheckNow`.

The Web Store serves its current version, which can be newer than the approved one, so the install is bound to what the user approved. The engine looks for an approved copy in another loaded regular profile: a Web Store extension at the approved version or newer that is not disabled for a permissions increase.

With one, the installer gets that copy's manifest as an `InstallApproval` with a loose manifest check and the approved version as the minimum, so a package that asks for more permissions or is older is rejected. Without one, only the approved version itself installs (`set_expected_version`); if the Web Store has moved on, the install fails with *Install failed*. The next reconcile of that profile retries it, and it succeeds once a profile with an approved copy is loaded at the same time. The manager page is loaded only from the app bundle, and popup views are borrowed for their native lifetime.

`scripts/test-global-extension-install.py` (flag `--probe-global-extension-install`, `GlobalExtensionInstallProbe.swift`) proves the install against the real Web Store. It is not a CI runner because it needs the network. It reads the store's current version from the update check, then one hidden launch per language starts from a saved global catalog that lists the extension at that version (and an ID the store does not serve), as a browser that made them global earlier leaves it.

Reconcile installs the extension into two profiles without a copy; the probe waits for both `installCompleted` events and checks each profile lists the extension from the Web Store at that version, with its own `Extensions/<id>` folder. It uninstalls the copy in the second profile and reconciles, which installs it again against the first profile's approved copy.

An ID the store does not serve must fail in both profiles, show *Install failed*, and be retried by the next reconcile. It renders the global extensions settings section in English and Hebrew. `SimpleURLLoader` writes the CRX to its temp file with `BEST_EFFORT` tasks, which Chromium holds until startup completes; startup completes when a visible tab loads, so the hidden probe sets the 5 second failsafe like the extension update runner ([[Extension_Updates]]). Without it the download stalls for the 3 minute failsafe. See [[Profile_Space_Isolation]].
