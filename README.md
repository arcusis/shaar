<div align="center">

<img src=".github/assets/shaar-icon.png" alt="Shaar app icon" width="96">

# Shaar

Shaar is a free, open-source browser for the Mac with a native interface, built on Chromium.<br>
Your tabs are in a sidebar, sorted into Spaces, and each profile has its own sign-ins, history and extensions.

[**Download Shaar for Mac**](https://github.com/arcusis/shaar/releases/latest) &nbsp;·&nbsp; macOS 26 or later &nbsp;·&nbsp; Apple silicon

<img src="website/screens/hero.webp" alt="A Shaar window: the sidebar with Favorites, a pinned tab and an open folder, and a web page beside it" width="860">

[Website](https://shaar.arcusis.com) ·
[Handbook](https://shaar.arcusis.com/handbook/) ·
[Features](#features) ·
[Install](#install) ·
[Build from source](#build-from-source) ·
[Roadmap](#roadmap) ·
[Contributing](#contributing)

[![Latest release](https://img.shields.io/github/v/release/arcusis/shaar?label=release&color=45BC52)](https://github.com/arcusis/shaar/releases/latest)
[![Source checks](https://github.com/arcusis/shaar/actions/workflows/source-checks.yml/badge.svg?branch=production)](https://github.com/arcusis/shaar/actions/workflows/source-checks.yml)
[![License: MPL-2.0](https://img.shields.io/badge/license-MPL--2.0-026748)](LICENSE)

</div>

## Status

> [!NOTE]
> Shaar is in **early public beta**. It is usable day to day, but expect rough edges and missing features. Please report problems and ideas in [GitHub Issues](https://github.com/arcusis/shaar/issues).

The name Shaar (Hebrew שער) means “gateway”.

## Features

### Spaces and profiles

Organize browsing into **Spaces**, each with its own tabs, pinned tabs, folders and theme color. Spaces belong to **profiles**, and every profile keeps its own cookies, sign-ins, history and extensions, so work and personal browsing never mix. Library → Spaces shows every Space at a glance in its own color.

<p align="center">
  <img src="website/screens/spaces.webp" alt="Library Spaces: three Spaces side by side, each with its own color, icon, folder and tabs" width="760">
</p>

### Profile onboarding with your accounts

Choose a name, icon and color for your profile. You can connect one **Google**, **Microsoft** or **Apple** account per profile, or skip sign-in. Spaces that use the same profile share that sign-in.

<p align="center">
  <img src="website/screens/profiles.webp" alt="Settings, Profiles: the Work profile beside the Home and Studio profiles" width="760">
</p>

### Nativ (⌘T)

Search open tabs, favorites, history, bookmarks and browser actions. Four round buttons beside the search field filter results. The selected row shows what Enter will do, and the panel respects Reduce Motion.

### Clean links

**Command-Shift-C** copies the current page's link without tracking parameters: `utm_*`, `fbclid`, `gclid`, Instagram `igsh`, X share codes, Amazon referral segments and more. Parameters a page needs, such as a YouTube timestamp, stay.

### Extensions

Install extensions from the Chrome Web Store through Shaar's native consent sheet. Extension popups dock in a right-hand **side drawer** that stays open when you switch apps. Each profile keeps its own extensions and storage. **Settings → Extensions** lists every extension once, with a switch for each profile. **Use in All Profiles** makes a Chrome Web Store extension one that every regular profile shares: it is installed everywhere, keeps one toolbar pin order, and shares its storage, so signing in to an extension such as a password manager or a VPN once applies in every profile. Private windows keep their own storage. Shaar disables Chromium's built-in password prompts. The Bitwarden extension can show its own passkey prompt. Shaar cannot use passkeys from iCloud Keychain yet.

<p align="center">
  <img src="website/screens/extensions-settings.webp" alt="Settings, Extensions: every extension in one list, with a switch for each profile" width="620">
</p>

### Smart Mini windows

Links opened from CLI tools, MCP servers, or other Mac apps open in a lightweight **Mini window** routed automatically to the matching Space and profile using OAuth hints (`login_hint`, `hd`, `domain_hint`), unique site ownership, and remembered profile switches.

### AI agents

Programs such as Claude Code and Codex can use Shaar when you turn on **Let AI agents use Shaar** in **Settings → AI Agents**. An agent reads pages, clicks, types, and opens and closes tabs, with everything you are signed in to. Shaar does not ask at each step; you set the rules in the agent. A tab in use has a sign in the sidebar, and **Stop AI in this tab** in its menu ends the work there. Agents never see private windows. Other programs connect through MCP or the `shaar` command.

### And more

- **Media, meetings & smart PiP:** Native edge-to-edge HTML5 fullscreen video, smart multi-screen automatic Picture-in-Picture (for playing videos and active Google Meet / Microsoft Teams calls), and sticky one-click mic/camera permissions.
- **Protected video:** Some streaming websites open in the web engine of macOS, in the same tab. Extensions do not work there. Shaar does not include Google Widevine, so some protected audio and video may not play.
- **Hebrew & right-to-left:** Full Hebrew UI and RTL layout support, with ASCII-aware letter shortcuts so `⌘C`/`⌘V`/`⌘T`/`⌘L`/`⌘W` work on any keyboard layout.
- **Search engines per profile:** Google, DuckDuckGo, Brave Search, Kagi, Startpage, Ecosia, Bing or Perplexity.
- **Library & sleeping tabs:** Downloads, media, and Spaces in a Library drawer, Split View, inactive tab sleeping, recently closed tabs, and find in page.
- **Developer tools:** Press `F12` or `⌥⌘I` for Chromium Developer Tools with Shaar panels, plus Shaar Inspector with **Copy for AI**.
- **History:** `⌘Y` opens your history as a page, day by day with a calendar. It is kept for one year unless you choose 3 months or forever.
- **Import and export:** bring Spaces, bookmarks, history and tabs from Arc, Chrome, Firefox or Edge, see what was found before anything is copied, and undo it. Passwords, cookies and extensions do not come along. Export your bookmarks to one file.
- **Private windows** in the same profile share temporary site data until you close the last private window for that profile. Downloaded files stay on your Mac.
- **Automatic updates** through [Sparkle](https://sparkle-project.org), signed with EdDSA and served from this repository's releases.
- **Website permissions** that follow macOS privacy settings for the camera, microphone, location, notifications, and MIDI.

Read the full [**Shaar Handbook**](https://shaar.arcusis.com/handbook/) for walkthroughs, shortcuts, and screenshots.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon

## Install

Download the latest `Shaar_<version>_aarch64.dmg` from the [latest release](https://github.com/arcusis/shaar/releases/latest), open it and drag Shaar to Applications. Releases are signed with Developer ID and notarized by Apple. Shaar checks for updates automatically; you can also choose **Shaar → Check for Updates…**.

The full release list also contains engine builds, which only the build scripts use. [Versions](Notebook/Versions.md) explains the version numbers.

## Build from source

You need Xcode 26 or later with Swift 6.2 or later, plus `bash`, `curl`, `jq` and Python 3.13 (see `.python-version`). The bundle, release and test scripts use the repository's `.venv/bin/python`, which `scripts/bootstrap.sh` creates once per checkout:

```sh
git clone https://github.com/arcusis/shaar.git
cd shaar
bash scripts/bootstrap.sh

# Build the full app with the pinned Chromium engine
bash scripts/bundle-app.sh --with-engine
open build/Shaar.app
```

The bundle script downloads the pinned engine, verifies its digest and payload, and signs the result ad hoc for local use. For a quick UI-only shell without the engine:

```sh
swift build
swift run ArcusisBrowser
```

More detail, including building the engine from source, is in [Build and Run](Notebook/Build_And_Run.md).

## Architecture

```text
┌──────────────────────────────────────────────────────────────┐
│ Shaar (executable)                                           │
│  └─ ArcusisBrowser  SwiftUI + AppKit app: windows, sidebar,  │
│                     Spaces, settings, launcher, consent UI   │
│      ├─ BrowserCore      sessions, profiles, search, links,  │
│      │                   update feed — pure Swift, no UI     │
│      └─ ChromiumBridge   Objective-C++ bridge to the engine  │
│              └─ Chromium Framework (pinned Shaar build)      │
│ shaar (command line, inside the app) ─ ShaarAgentProtocol    │
│        AI programs reach the running app through it          │
└──────────────────────────────────────────────────────────────┘
ShaarVerification — separate harness that drives the real engine in tests; never shipped
```

| Module | Role |
|---|---|
| `Sources/ArcusisBrowser` | The app: windows, sidebar, Spaces, Library, settings, Nativ, extension and permission consent. |
| `Sources/BrowserCore` | Platform-independent model: sessions, profiles, workspaces, search, clean links, update feed. |
| `Sources/ChromiumBridge` | Objective-C++ bridge between Swift and the Chromium framework. |
| `Sources/Shaar` | The thin executable that starts the app. |
| `Sources/ShaarCLI`, `Sources/ShaarAgentProtocol` | The `shaar` command shipped inside the app, through which AI programs use the browser, and the protocol it speaks with the app. |
| `Sources/ShaarEngineABI`, `Sources/ShaarEngineC` | Swift adapter for the engine's extension interface, and the C header of the engine interface for its contract tests. |
| `Sources/ChromiumBridgeVerification` | Test-only entry points into the engine bridge, used by the harness and tests. |
| `Sources/CSQLite` | Module map for the system SQLite library. |
| `Sources/ShaarVerification` | Verification harness for engine probes; built separately and never distributed. |

Design notes live in the [Notebook](Notebook/_INDEX_Main.md), starting with [Browser Architecture](Notebook/Browser_Architecture.md) and the [Engine Interop Boundary](Notebook/Engine_Interop_Boundary.md).

## Testing

```sh
swift test                                                  # unit and integration tests
swift format lint --strict --recursive Package.swift Sources Tests
.venv/bin/python scripts/test-python.py                     # script and release tooling tests
bash scripts/test-engine.sh                                 # real-engine probes (initial and restart)
.venv/bin/python scripts/test-python.py --pattern test_hooks # one Python test module
```

Every pull request that changes code runs the same checks on GitHub-hosted runners, including the engine probes against the pinned Chromium build, a release bundle build and visual captures. Documentation-only changes skip the native build and tests. See [Test Coverage](Notebook/Test_Coverage.md) and the [Verification Harness](Notebook/Verification_Harness.md).

## Project layout

| Path | Contents |
|---|---|
| `Sources/` | App, core model, Chromium bridge, executable and verification harness |
| `Tests/` | Swift unit, integration and visual tests; Python tests for scripts |
| `Resources/` | App resources, icons and the bundled extension manager |
| `Branding/` | Logo, app icon and the [brand guide](Branding/DESIGN.md) |
| `ThirdParty/` | Pinned upstream inputs with their licenses and notices |
| `scripts/` | Build, bundle, release and verification tools |
| `website/` | The public website and handbook |
| `marketing/` | Sources for the App Store listing and preview |
| `Notebook/` | Architecture, design and verification notes |

## Roadmap

Planned work is grouped into [milestones](https://github.com/arcusis/shaar/milestones). There are no dates: a version comes out when its tests pass.

- [Shaar 0.3.7](https://github.com/arcusis/shaar/milestone/10) is the next version.
- [Mac App Store 1.0](https://github.com/arcusis/shaar/milestone/8) is the edition for the Mac App Store.
- [Later](https://github.com/arcusis/shaar/milestone/9) holds work without a version.

## Contributing

Contributions are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) for the build, test and commit conventions, and the [Code of Conduct](CODE_OF_CONDUCT.md). A good place to start is the list of [open issues](https://github.com/arcusis/shaar/issues).

## Security

Please report vulnerabilities privately through [GitHub Security Advisories](https://github.com/arcusis/shaar/security/advisories/new), not public issues. See [SECURITY.md](SECURITY.md).

## Credits

Shaar's design is inspired by [Arc](https://arc.net) by The Browser Company; Shaar is independent and not affiliated with them. It is built on [Chromium](https://www.chromium.org) through the Shaar engine and uses [Sparkle](https://sparkle-project.org) for updates. See [CREDITS.md](CREDITS.md) for full acknowledgements, and [NOTICE](NOTICE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for third-party licenses.

## License

Shaar is licensed under the [Mozilla Public License 2.0](LICENSE).
Copyright © 2026 Arcusis LTD.

<div align="center">
<br>
<img src="Branding/shaar-logo.svg" alt="Shaar logo" width="56">
</div>
