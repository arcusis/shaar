# Extension updates

Installed Chrome Web Store extensions update through Chromium's extension updater. When a profile's installed extensions load, the updater checks once (after browser startup completes) and then about every five hours. Web Store items go through `update_client`, which speaks the JSON update protocol 4.0. Extensions with their own update URL use the older XML downloader, which ungoogled-chromium stops from fetching anything (`disable-webstore-urls.patch` removes the loop that starts its manifest fetches). Pending installs, such as a global extension missing from a profile, would also go through it, so Shaar installs those with a direct Web Store download instead ([[Shared_Extension_Home]], #3794).

## Why updates never ran (#3896)

Two upstream ungoogled-chromium changes blocked them:

- `patches/core/ungoogled-chromium/block-requests.patch` puts a bare `return;` at the top of `UpdateCheckerImpl::CheckForUpdates` (`components/update_client/update_checker.cc`). Every `update_client` check stops before any request and its callback never runs.
- Domain substitution turns the default JSON endpoint into `update.9oo91eapis.qjz9zk`, which does not resolve.

Patch `0182-shaar-web-store-extension-updates.patch` fixes both, for the extension updater only:

- `update_client::Configurator` gains `AllowsUpdateChecks()`, false by default. Only `ChromeUpdateClientConfig` returns true, under `--shaar-embedder`. The component updater stays blocked and sends nothing.
- With no store override, `ChromeUpdateClientConfig` sends extension checks to `https://update.googleapis.com/service/update2/json`. HTTPS, CUP response signing and the CRX publisher proof stay required.
- No event pings go to Google, and no cookies are attached to update requests.
- An installed extension that is not from the Web Store, but would be checked through the store endpoint (an empty or store update URL), is left out of the check. Its ID is never sent to Google.

Unchanged: the XML downloader can retry a CRX download with cookies after a 401 or 403. Installs from Google hosts take that path.

## How it is verified

`scripts/test-extension-update.py` (runner `extension-update`, see [[Engine_Test_Strategy]]) puts a signed 1.0 CRX in the probe's per-user `External Extensions` folder. It then restarts the hidden verification bundle while a loopback server, set through `--apps-gallery-update-url`, offers 2.0. The receipt must show the update check for 1.0, the CRX download and version 2.0 installed.

Chromium holds `BEST_EFFORT` tasks, including the updater's first check, until startup completes. Startup completes when a visible tab loads, so hidden probe windows would wait for the 3 minute failsafe. The runner sets the failsafe to 5 seconds through `ImprovedStartupBestEffortDelay:StartupDelayFailsafeTimeout/5s`.

Related: [[Extension_Consent]], [[Engine_Module_extensions]], [[Engine_Source_Build]].
