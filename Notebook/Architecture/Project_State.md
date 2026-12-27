# Project state

Shaar is a native macOS browser in public beta ([[Product_Identity]]). The SwiftUI and AppKit shell embeds a pinned Chromium framework. Shaar supports Profiles for separate browser data, Spaces for tab organization, normal and private windows, a command launcher, bookmarks and history, downloads, extensions, AI control ([[AI_Control]]), a sidebar media player and automatic picture-in-picture. Some pages, such as players of protected video, run in the web engine of macOS ([[Protected_Video]]).

A Profile owns accounts, engine data and preferences. A Space uses one Profile and owns its tabs and theme. Spaces that share a Profile share its website accounts. Each window owns its live tabs and selection.

The package targets macOS 26 and Swift 6.2. `scripts/release-config.sh` names the current version and build, and `ThirdParty/ChromiumEngine/pin.json` the engine; see [[Versions]] and [[Releasing]]. App builds use the prebuilt, hash-pinned framework. Chromium source builds run on a separate build Mac; see [[Engine_Source_Build]].

## 0.3.7 design decisions

The following notes describe engineering targets and regression checks. Use [[Versions]] and the release configuration to identify shipped builds.

- [[Hardware_Adaptive_Performance]] and [[120Hz_Rendering_And_Resize_Guardrails]]
- [[AI_Speed_And_Token_Economy]] and [[Next_Gen_F12_Workbench]]
- [[Engine_74_Performance_And_PGO]] and [[CICD_Performance_Guardrails]]

## Modules

- `Sources/ArcusisBrowser`: the app, its windows, the browser store, command launcher, settings, library, Inspector, WebKit pages and feature coordinators.
- `Sources/BrowserCore`: browser state and rules without UI: profiles, Spaces, tabs, sessions, permissions, import, sleeping tabs and persistence.
- `Sources/ChromiumBridge`: the Objective-C++ boundary to the engine.
- `Sources/ShaarEngineABI`: the extensions adapter and the shared extension home. `Sources/ShaarEngineC`: the C ABI header.
- `Sources/ShaarCLI` and `Sources/ShaarAgentProtocol`: the agent CLI and its application protocol.
- `Sources/ShaarVerification` and `Sources/ChromiumBridgeVerification`: hidden probes and their bridge. They are not part of the shipped app; see [[Verification_Harness]].
- `ThirdParty/ChromiumEngine`: the Shaar layer and the ordered patch set for Chromium. Every patch file is named in a manifest; Git history keeps the retired ones.
- `Tests` holds Swift and Python tests, `scripts` the repository checks and CI, `website` the public site.

## Request routing

Views send user actions to app coordinators and `BrowserStore`. BrowserCore checks scope and rules, then the app calls the engine through `ChromiumBridge` and the Shaar ABI. Engine events return through the bridge to `BrowserRuntimeEvents` and `BrowserRuntimeRouter`, which update the owning window. Profile, window, tab and private session stay bound along this path, and stale or foreign events and replies are rejected. See [[Browser_Architecture]], [[Engine_Interop_Boundary]] and [[Engine_ABI_Conventions]].

## Ownership and validation

- The C, Objective-C++ and Swift boundary has explicit handle lifetimes and asynchronous replies that can race a close or restart. Handles are cleared when the engine stops and each reply completes once.
- Never infer a profile, Space, window, tab or private session from a path or an untrusted identifier; see [[Profile_Space_Isolation]] and [[Private_Browsing]].
- Import and persistence code reads data on disk that can be malformed, truncated or changed meanwhile, so every read is bounded and checked; see [[Session_Durability]].
- Source builds and fixtures prove only their own code and integration points, not behavior of the shipped engine, signing or distribution; see [[Source_And_Native_Verification]].

## Website

`https://shaar.arcusis.com` is served by the `shaar-website` Cloudflare Worker. There is no staging site. CI checks the website without Cloudflare credentials and never deploys: maintainers deploy manually as [website/README.md](../../website/README.md) describes. See [[Public_Website_Design]].

## Known limits

- The release does not include Google Widevine. Protected video plays where the site works with the web engine of macOS.
- Shaar turns FedCM sign-in prompts off, so some sites ask you to sign in another way.
- Shaar cannot use passkeys from iCloud Keychain ([issue #296](https://github.com/arcusis/shaar/issues/296)). Bitwarden supports passkey prompts; see [[Bitwarden_Compatibility]].

Related: [[Build_And_Run]], [[Notebook_Maintenance]].
