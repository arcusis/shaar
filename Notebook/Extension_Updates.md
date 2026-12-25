# Extension updates

Installed Chrome Web Store extensions update through Chromium's extension updater. When a profile's installed extensions load, the updater checks once (after browser startup completes) and then about every five hours. Web Store items go through `update_client`, which speaks the JSON update protocol 4.0. Extensions with their own update URL use the older XML downloader, which ungoogled-chromium stops from fetching anything (`disable-webstore-urls.patch` removes the loop that starts its manifest fetches). Pending installs, such as a global extension missing from a profile, would also go through it, so Shaar installs those with a direct Web Store download instead ([[Shared_Extension_Home]]).

## The patch

ungoogled-chromium blocks every `update_client` check and replaces the store address with one that does not resolve. Patch `0182-shaar-web-store-extension-updates.patch` opens both again, for the extension updater only:

- `update_client::Configurator` gains `AllowsUpdateChecks()`, false by default. Only `ChromeUpdateClientConfig` returns true, under `--shaar-embedder`. The component updater stays blocked and sends nothing.
- With no store override, `ChromeUpdateClientConfig` sends extension checks to `https://update.googleapis.com/service/update2/json`. HTTPS, CUP response signing and the CRX publisher proof stay required.
- No event pings go to Google, and no cookies are attached to update requests.
- An installed extension that is not from the Web Store, but would be checked through the store endpoint (an empty or store update URL), is left out of the check. Its ID is never sent to Google.

## How it is verified

`scripts/test-extension-update.py` (runner `extension-update`, see [[Engine_Test_Strategy]]) puts a signed 1.0 CRX in the probe's per-user `External Extensions` folder. It then restarts the hidden verification bundle while a loopback server, set through `--apps-gallery-update-url`, offers 2.0. The receipt must show the update check for 1.0, the CRX download and version 2.0 installed.

Chromium holds `BEST_EFFORT` tasks, including the updater's first check, until startup completes. Startup completes when a visible tab loads, so hidden probe windows would wait for the 3 minute failsafe. The runner sets the failsafe to 5 seconds through `ImprovedStartupBestEffortDelay:StartupDelayFailsafeTimeout/5s`.

Related: [[Extension_Consent]], [[Engine_Source_Build]].
