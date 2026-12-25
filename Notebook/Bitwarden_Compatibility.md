# Bitwarden extension compatibility

Bitwarden is supported as a regular Chromium extension through Shaar's global extension support. The compatibility probe installs the signed Chrome Web Store extension into a disposable Profile and checks its onboarding and restart behavior:

```sh
bash scripts/test-engine.sh --bitwarden
```

The probe does not enter vault credentials or access an existing account. Results cover this extension flow only; they do not establish every Bitwarden feature or vendor support commitment.

## What the engine does for it

- **Persistent side drawer:** Extension popups dock in a right-hand side drawer (`340–420pt`) that stays open when switching to other apps (such as Apple Passwords) and keeps focus/visibility synced without fighting Chromium auto-resize.
- **`window.close()` lifecycle:** `shaar_extension_views.mm` binds `ExtensionHost::SetCloseHandler` so popups closing themselves after autofill do not hit `ExtensionHost::Close()`'s null-handler `SIGTRAP`.
- **Bitwarden passkeys (FIDO2):** `shaar_windows_tabs_lifecycle.cc` and `NativeBrowserHost.swift` allow MV3 service workers to open `TYPE_POPUP` / `TYPE_APP_POPUP` windows without a Blink user gesture so Bitwarden's own passkey confirmation dialog opens directly instead of falling back to Apple Passkeys.
- **Active tab & browser state:** `shaar_extensions.cc` runs `RunAction` before `OpenPopup` (granting `activeTab`), and `shaar_windows_tabs_handlers.cc` notifies Chromium 157's `GlobalBrowserCollection` on profile/tab activation.
- **Permissions & built-in password conflicts:** `chrome.permissions.request` prompts from extension popups route through `ShaarShowInstallPrompt`, and Chromium's built-in password manager prompts are suppressed so they do not conflict with Bitwarden.

## Bitwarden passkeys versus iCloud Keychain passkeys

These are two separate features.

- **Bitwarden passkeys** are handled inside the extension. Shaar lets the extension's service worker open its own confirmation window.
- **iCloud Keychain passkeys** come from the system and need Apple's Web Browser Public Key Credential entitlement. Shaar cannot use them yet ([#296](https://github.com/arcusis/shaar/issues/296)). When a site offers a choice, use "Try another way" or the extension's prompt.

The test extension of the repository also shows that a storage change event can arrive before a consumer's cache has the new value, so a consumer has to wait for its refresh.

Related: [[Extension_Consent]], [[Project_State]].
