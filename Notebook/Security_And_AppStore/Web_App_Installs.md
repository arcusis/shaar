# Shaar installs no web apps

Chromium lets a page ask to be installed as an app, with its own button (`beforeinstallprompt`) or with the newer `navigator.install()`. Shaar has no windows for such apps, and the question opened in Chromium's own window, which Shaar keeps hidden. The page then waited for an answer that nobody could give.

Patch 0214 switches this off in Shaar, in the same way as Chromium does in a private window:

- `AreWebAppsUserInstallable()` is false for every profile. No `beforeinstallprompt` is sent, so sites that wait for it do not offer their button.
- `navigator.install()` ends at once with an `AbortError`. Without the second change in the patch the engine would stop there, because it knows no reason for an ordinary profile.
- Extensions hear that they cannot install a web app.

Users lose nothing, because the question was never seen. When Shaar installs web apps one day, remove the patch and show the question in Shaar's window as in [[Certificate_Choice]].

Read in the source and compiled, not seen in a running engine. Source checks: `Tests/ShaarEngineSourceBuildTests/test_no_web_app_installs_patch.py`.
