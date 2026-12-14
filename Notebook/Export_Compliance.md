# Export compliance (encryption)

This note records Arcusis's App Store Connect declaration and the engineering inventory for the Chromium engine pinned in `ThirdParty/ChromiumEngine/appstore-pin.json`.

## Answer

- Uses encryption: yes.
- Arcusis classifies the App Store build as using exempt, standard encryption for App Store Connect. The build uses published cryptographic mechanisms provided by Chromium and macOS.
- `release-appstore.sh` sets `ITSAppUsesNonExemptEncryption` to Boolean `false` in the App Store `Info.plist` before signing. Apple uses this key to record the declaration for the build. [Apple's property list documentation](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)

## Inventory

| Use | Provided by | Cryptography | App Store build |
| --- | --- | --- | --- |
| HTTPS and HTTP/3 web traffic | Chromium networking, BoringSSL and QUICHE (`net/socket/ssl_client_socket_impl.cc`, `net/ssl/ssl_config.cc`, `net/third_party/quiche`) | TLS 1.2 and 1.3 for HTTPS, TLS 1.3 for HTTP/3 over QUIC. Examples include AES-GCM, ChaCha20-Poly1305, and ECDSA or RSA signatures. Chromium's TLS group list includes X25519 with ML-KEM-768. | Included. |
| Certificate verification | Chromium verifier with Chrome Root Store and macOS local trust settings (`net/cert/cert_verify_proc.cc`, `net/cert/internal/system_trust_store.cc`) | X.509 certificate-chain verification, including RSA and ECDSA signatures. | Included. |
| HTTPS for typed addresses with an omitted scheme | `NavigationInput.address` in [CommandSearch.swift](../Sources/BrowserCore/CommandSearch.swift) defaults to HTTPS and preserves explicit HTTP or HTTPS URLs. | Uses Chromium TLS when the resulting connection is HTTPS. | Included. |
| Cookie and saved-credential encryption at rest | Chromium OSCrypt, macOS Keychain key provider (`components/os_crypt/async/browser/keychain_key_provider.mm`) and [Shaar Safe Storage](../ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/storage_keychain/shaar_storage_keychain.cc) | The macOS Keychain provider derives an AES-128-CBC key using PBKDF2-HMAC-SHA-1. | Included. |
| Web Crypto API for websites | Blink and Chromium WebCrypto with BoringSSL (`third_party/blink/renderer/modules/crypto/subtle_crypto.cc`, `components/webcrypto/BUILD.gn`) | Published algorithms exposed by Chromium, including AES, RSA, elliptic-curve operations and HMAC. | Included. |
| Passkeys and security keys (WebAuthn) | Chromium WebAuthn and FIDO (`content/browser/webauth`, `device/fido`), including macOS authenticator code | FIDO and WebAuthn public-key authentication, including ECDSA P-256. | WebAuthn code is included. [App Store signing](../scripts/appstore_signing.py) omits the browser entitlement used for iCloud Keychain passkeys. |
| DNS over HTTPS | Chromium Secure DNS configuration and resolver (`chrome/browser/net/secure_dns_config.cc`, `net/dns/dns_transaction.cc`) | Uses HTTPS for DNS when Chromium's resolver selects a DoH endpoint. | Engine support is included. Shaar exposes no native DoH setting. |
| App and installer signatures | Apple `codesign` and `productbuild`, invoked by [release-appstore.sh](../scripts/release-appstore.sh) | Platform code signing and installer signing. | Included. |
| Update signatures | Sparkle with the Ed25519 feed key described in [[Releasing]] | Ed25519 | [Package.swift](../Package.swift) excludes Sparkle in the App Store variant. |
| Extensions | Chromium extensions engine and Shaar's [extension install flow](../Sources/ArcusisBrowser/BrowserEngine.swift) | Extensions can use the browser cryptography APIs listed above. | The pinned engine enables extensions. App Store extension distribution policy is tracked in [#3827](https://github.com/arcusis/shaar/issues/3827). |

Shaar stores browser profile data locally. This inventory covers the shipped browser and engine. Websites and third-party extensions can run their own cryptographic code.

Related: [[App_Store_Listing]], [[Releasing]], [[Engine_MAS_Build]], [[Engine_Module_storage-keychain]].
