# Bitwarden extension compatibility

Bitwarden is supported as a regular Chromium extension through Shaar's global extension support. The compatibility probe installs the signed Chrome Web Store extension into a disposable Profile and checks its onboarding and restart behavior:

```sh
bash scripts/test-engine.sh --bitwarden
```

The probe does not enter vault credentials or access an existing account. Results cover this extension flow only; they do not establish every Bitwarden feature or vendor support commitment.

## Runtime & engine requirements (`shaar.54`+)

- **Persistent side drawer:** Extension popups dock in a right-hand side drawer (`340–420pt`) that stays open when switching to other apps (such as Apple Passwords) and keeps focus/visibility synced without fighting Chromium auto-resize.
- **`window.close()` lifecycle:** `shaar_extension_views.mm` binds `ExtensionHost::SetCloseHandler` so popups closing themselves after autofill do not hit `ExtensionHost::Close()`'s null-handler `SIGTRAP`.
- **Bitwarden passkeys (FIDO2):** `shaar_windows_tabs_lifecycle.cc` and `NativeBrowserHost.swift` allow MV3 service workers to open `TYPE_POPUP` / `TYPE_APP_POPUP` windows without a Blink user gesture so Bitwarden's own passkey confirmation dialog opens directly instead of falling back to Apple Passkeys.
- **Active tab & browser state:** `shaar_extensions.cc` runs `RunAction` before `OpenPopup` (granting `activeTab`), and `shaar_windows_tabs_handlers.cc` notifies Chromium 157's `GlobalBrowserCollection` on profile/tab activation.
- **Permissions & built-in password conflicts:** `chrome.permissions.request` prompts from extension popups route through `ShaarShowInstallPrompt`, and Chromium's built-in password manager prompts are suppressed so they do not conflict with Bitwarden.

## Bitwarden passkeys versus iCloud Keychain passkeys

These are two separate features and must not be described as one.

- **Bitwarden passkeys** are handled inside the extension. Shaar lets the extension's service worker open its own confirmation popup, so the prompt appears directly. This works in Shaar 0.3.0 and 0.3.1.
- **iCloud Keychain passkeys** come from the system through a Developer ID provisioning profile and the Web Browser Public Key Credential entitlement. Shaar 0.3.1 cannot use them ([issue #296](https://github.com/arcusis/shaar/issues/296)); the public download page says so. Signing requirements are in [[Releasing]]. When a site offers a passkey choice, use "Try another way" or the extension's prompt.

Related: [[Extension_Consent]], [[Extension_Storage_Verification]], [[Project_State]], [[Engine_Module_extensions]].
