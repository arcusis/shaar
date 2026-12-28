<div align="center">

<img src=".github/assets/shaar-icon.png" alt="Shaar app icon" width="96">

# Shaar

**A native Mac browser built on Chromium, with Spaces, localhost tools and built-in MCP.**

[![Latest release](https://img.shields.io/github/v/release/arcusis/shaar?label=release&color=026748)](https://github.com/arcusis/shaar/releases/latest)
[![Source checks CI](https://github.com/arcusis/shaar/actions/workflows/source-checks.yml/badge.svg?branch=production)](https://github.com/arcusis/shaar/actions/workflows/source-checks.yml)
[![License: MPL-2.0](https://img.shields.io/badge/license-MPL--2.0-026748)](LICENSE)
[![macOS 26+ on Apple silicon](https://img.shields.io/badge/macOS_26%2B-Apple_silicon-34383D)](#requirements)
[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-D94B26)](Package.swift)
[![MCP Ready](https://img.shields.io/badge/MCP-Ready-026748)](#ai-agents)
[![GitHub Discussions](https://img.shields.io/badge/GitHub-Discussions-5363B0)](https://github.com/arcusis/shaar/discussions)

[**Download Shaar for Mac**](https://github.com/arcusis/shaar/releases/latest) ·
[Website](https://shaar.arcusis.com) ·
[Handbook](https://shaar.arcusis.com/handbook/) ·
[Build from source](#build-from-source) ·
[Roadmap](#roadmap)

<img src="website/screens/hero.webp" alt="Shaar showing Favorites, a pinned tab and an open folder in the sidebar beside a web page" width="860">

</div>

- **Native on Mac.** Organize tabs in [Spaces](#spaces-and-profiles) and choose which ones share a sign-in. Shaar uses Swift 6.2, SwiftUI and AppKit with Liquid Glass on macOS 26.
- **Built-in [MCP and CLI](#ai-agents).** Let a coding agent work in your signed-in tabs over an authenticated local connection. No separate headless Chrome session or second login required.
- **[Localhost DevTools](#localhost-devtools).** Press `F12` to see server logs beside browser errors, compare HTML before and after hydration, or find the element causing a horizontal scrollbar.

> [!NOTE]
> Shaar is free, open source and in **early public beta**. Expect rough edges and missing features. [Report a bug](https://github.com/arcusis/shaar/issues) or [ask the community](https://github.com/arcusis/shaar/discussions).

[Install](#install) · [Agent setup](#ai-agents) · [Performance](#performance-and-scale) · [Comparison](#comparison) · [Features](#features) · [Architecture](#architecture) · [Contributing](#contributing)

## What’s new in Shaar 0.3.7

[Version 0.3.7, build 14](Notebook/Release_And_CI/Versions.md) pairs **Engine 74** (Chromium 157 with PGO and ThinLTO) with a faster way to work across Spaces. These are the highlights planned for the release.

- **On your Mac.** Sidebar animations, window resizing and Space switching target 120 Hz on supported displays. Shaar adapts the number of tabs it keeps awake to the Mac, from an 8 GB MacBook Air to a 128 GB Mac Studio.
- **Opus Settings and onboarding.** Set up a profile in four steps, then search Settings in English or Hebrew with `⌘F`. Hebrew layouts follow right-to-left reading order. Find saved Spaces, Favorites and tabs in Spotlight through CoreSpotlight.
- **AI automation.** Development builds report **4.6–6× faster** automation on selected workflows. The [100% browser control target](Notebook/AI_Agents/AI_Speed_And_Token_Economy.md) covers regular browsing through the CLI and MCP, including nested folders, pinned tabs, profiles and supported settings. Private windows stay off limits.
- **Next-generation F12 DevTools.** [Mock a failing request, compare screen sizes or trace a layout shift](#localhost-devtools) without leaving the browser.

## Requirements

A Mac with Apple silicon running macOS 26 or later.

## Install

Download `Shaar_<version>_aarch64.dmg` from the [latest release](https://github.com/arcusis/shaar/releases/latest), open it and drag Shaar to Applications. Releases are signed with Developer ID and notarized by Apple. Shaar checks for updates automatically. To check manually, choose **Shaar → Check for Updates…**.

The full release list also contains engine builds, which only the build scripts use. [Versions](Notebook/Release_And_CI/Versions.md) explains the version numbers.

## AI agents

The direct download includes the `shaar` CLI and a Model Context Protocol (MCP) server. The Mac App Store edition omits both.

> [!IMPORTANT]
> While access is on, **any program running as your macOS user** can read and act in all regular profiles, including signed-in accounts. Shaar never prompts for individual actions. Set limits in your agent. Private windows are excluded.

Open Shaar from Applications. In **Settings → AI Agents**, turn on **Let AI agents use Shaar**. Click **Connect** beside your client or run its command below. Each command registers `shaar mcp` and leaves approval prompts to the client.

| Client | Run in Terminal |
| --- | --- |
| Claude Code | `/Applications/Shaar.app/Contents/MacOS/shaar setup claude --ask` |
| Codex | `/Applications/Shaar.app/Contents/MacOS/shaar setup codex --ask` |
| Cursor | `/Applications/Shaar.app/Contents/MacOS/shaar setup cursor --ask` |

For clients that read `mcpServers` JSON, merge this entry into their configuration.

```json
{"mcpServers":{"shaar":{"command":"/Applications/Shaar.app/Contents/MacOS/shaar","args":["mcp"]}}}
```

Restart your client and try **“List my open Shaar tabs and tell me which ones are running on localhost.”**

Choose **Stop AI in this tab** from a tab’s sidebar menu to end access there, or turn off the switch in Settings for all tabs. For terminal use, choose **Install Command** in the same settings and run `shaar help`.

## Localhost DevTools

Open your app in Shaar and press `F12` or `⌥⌘I` for Chromium DevTools. Start with these Shaar panels.

| What you see | Where to look |
| --- | --- |
| A request fails in the browser | In **Server log**, choose **Connect log file…**. New lines from your local log appear alongside page messages in Console. |
| Content changes on first load | **Hydration** compares the server HTML with the DOM after hydration. |
| A narrow viewport scrolls sideways | **Overflow** lists elements that extend beyond the viewport. |
| You need to reproduce a timeout | Use **API mocking** to delay a response or return an error without changing the server. |
| A page jumps as it loads | Watch the **Vitals HUD** and use **Visual Overlays** to locate layout shifts and repaints. |
| A layout breaks only on mobile | Compare phone, tablet and desktop layouts in **Multi-Viewport**. |
| A stale response survives a reload | Check IndexedDB, caches and service workers in the **Storage Cockpit**. |
| A click changes the wrong element | Review the sequence of browser events in the **Event Scrubber**. |

In Shaar Inspector, **Live CSS Diff** tracks the styles you change. Use **Send to Agent** to copy the diff, the selected element or a redacted bundle to the clipboard.

## Performance and scale

The [workspace stress tests](Tests/BrowserCoreTests/WorkspaceScaleTests.swift) passed on an Apple M4 Pro with 10,000 saved tabs. The five agent results below are reported measurements from development builds. They vary with the page and workload.

| Workload | Apple M4 Pro | What the result covers |
| --- | ---: | --- |
| Workspace stress test | **10,000 tabs across 100 Spaces** | Ten profiles, nested folders, pinned splits and a JSON round trip |
| Batched agent workflow | **4.65× faster** | One batch compared with separate action requests |
| DOM mutation wait | **p95 ≤ 0.2 ms** | Time to detect a change in the DOM |
| Main-thread JSON blocking | **154× less time blocked** | Main-thread work only, excluding background decoding |
| Incremental snapshots | **Up to 99.5% fewer tokens** | A diff compared with a full snapshot |
| MCP socket round trip | **0.23 ms** | Steady-state local transport, excluding page work |

Follow work on [batching and diffs](https://github.com/arcusis/shaar/pull/4541), [waits](https://github.com/arcusis/shaar/pull/4538) and [persistent sockets](https://github.com/arcusis/shaar/pull/4540). To repeat the saved-workspace test after [setup](#build-from-source), run the following command. It exercises the workspace model without loading 10,000 live pages.

```sh
SPEEDUP_BENCHMARK=1 swift test --filter WorkspaceScaleTests
```

## Comparison

| Tool | Workspace or session | Developer tools and automation |
| --- | --- | --- |
| **Shaar** | Sidebar Spaces with shared or separate profiles | Chromium DevTools with localhost panels. Bundled MCP and CLI use signed-in tabs. |
| Chrome | Profiles and tab groups | Chrome DevTools and the separately installed [Chrome DevTools MCP](https://github.com/ChromeDevTools/chrome-devtools-mcp). |
| Arc | Sidebar Spaces, folders and pinned tabs | [Retired in December 2026](https://resources.arc.net/hc/en-us/articles/44412972248471-Arc-Sunset-Key-Dates-and-What-to-Expect). Shaar can import saved Arc data. |
| Safari | Profiles and Tab Groups | Web Inspector and [WebDriver](https://developer.apple.com/documentation/webkit/about-webdriver-for-safari) with isolated automation windows. |
| [Playwright MCP](https://github.com/microsoft/playwright-mcp) | Standalone automation server | Runs browser sessions or connects to existing Chrome and Edge tabs with an extension. |

## Features

### Spaces and profiles

Organize tabs, pins and folders into **Spaces**. Give each Space a color and assign it to a **profile**. Each profile has its own cookies, sign-ins, history and extensions. Open **Library → Spaces** to see all your Spaces.

<p align="center">
  <img src="website/screens/spaces.webp" alt="Library Spaces: three Spaces side by side, each with its own color, icon, folder and tabs" width="760">
</p>

### Connect an account

Choose a name, icon and color for your profile. You can connect one **Google**, **Microsoft** or **Apple** account per profile, or skip sign-in. Spaces that use the same profile share that sign-in.

<p align="center">
  <img src="website/screens/profiles.webp" alt="Settings, Profiles: the Work profile beside the Home and Studio profiles" width="760">
</p>

### Nativ (⌘T)

Search open tabs, favorites, history, bookmarks and browser actions. Four round buttons beside the search field filter results. The selected row shows what Enter will do, and the panel respects Reduce Motion.

### Clean links

Press **⇧⌘C** to copy a link without common tracking parameters such as `utm_*`, `fbclid` and `gclid`. Shaar keeps parameters the page needs, such as a YouTube timestamp.

### Extensions

Review permissions before installing an extension from the Chrome Web Store. Extension popups open in a side drawer that stays open when you switch apps.

Manage extensions in **Settings → Extensions**. By default, each profile has its own extensions and storage. **Use in All Profiles** shares an extension, its sign-in, storage and toolbar position across regular profiles. Private windows keep separate storage.

Shaar disables Chromium's built-in password prompts. Bitwarden can show its own passkey prompt. Shaar does not yet support passkeys from iCloud Keychain.

<p align="center">
  <img src="website/screens/extensions-settings.webp" alt="Settings, Extensions: every extension in one list, with a switch for each profile" width="620">
</p>

### Smart Mini windows

Links from other Mac apps and command-line tools open in a **Mini window**. Shaar uses sign-in hints, sites associated with a single profile and your past choices to select a Space and profile.

### Everyday browsing

- **Library and tabs.** Open the Library drawer for downloads, media and Spaces. View two tabs in Split View, put inactive tabs to sleep, reopen recently closed tabs or find text on a page.
- **Search and history.** Pick Google, DuckDuckGo, Brave Search, Kagi, Startpage, Ecosia, Bing or Perplexity per profile. Press `⌘Y` for a calendar of your history. Shaar keeps a year by default. You can choose three months or keep it indefinitely.
- **Hebrew and keyboard layouts.** The Hebrew interface reads right to left. Shortcuts such as `⌘C`, `⌘V`, `⌘T`, `⌘L` and `⌘W` work across keyboard layouts.
- **Media and meetings.** Use full-screen video or automatic Picture in Picture for videos, Google Meet and Microsoft Teams calls across displays.
- **Protected video.** Some sites use the macOS web engine in the same tab. Extensions are unavailable there. Shaar ships without Google Widevine, so some protected audio and video may fail to play.

### Data and privacy

- **Import and export.** Preview Spaces, bookmarks, history and tabs from Arc, Chrome, Firefox or Edge before importing. You can undo the import or export bookmarks to a file. Passwords, cookies and extensions stay in the original browser.
- **Private windows** in a profile share temporary site data until the last private window for that profile closes. Downloaded files stay on your Mac.
- **Website permissions** follow macOS privacy settings for the camera, microphone, location, notifications and MIDI.
- **Automatic updates** use [Sparkle](https://sparkle-project.org) for the direct download. The Mac App Store manages updates for its edition.

Read the full [**Shaar Handbook**](https://shaar.arcusis.com/handbook/) for walkthroughs, shortcuts, and screenshots.

## Build from source

You need Xcode 26 or later with Swift 6.2 or later, plus `bash`, `curl`, `jq` and Python 3.13 (see `.python-version`). Run `scripts/bootstrap.sh` once per checkout to create `.venv/bin/python` for the bundle, release and test scripts.

```sh
git clone https://github.com/arcusis/shaar.git
cd shaar
bash scripts/bootstrap.sh

# Build the full app with the pinned Chromium engine
bash scripts/bundle-app.sh --with-engine
open build/Shaar.app
```

The bundle script downloads the pinned engine, verifies its digest and payload, and signs the result ad hoc for local use. To try the UI without the engine, run the shell on its own.

```sh
swift build
swift run ArcusisBrowser
```

More detail, including building the engine from source, is in [Build and Run](Notebook/Architecture/Build_And_Run.md).

## Architecture

The [pinned Chromium 157 framework](ThirdParty/ChromiumEngine/pin.json) runs in the app process. The Swift shell handles both user actions and agent requests, including permission checks and tab selection.

```mermaid
flowchart LR
    agents["Coding agents"] <-->|MCP over stdio| cli["shaar mcp / CLI"]
    cli <-->|Local Unix socket| shell["SwiftUI + AppKit shell"]
    shell <-->|Objective-C++ bridge| engine["In-process Chromium 157"]
```

Both ends of the socket verify the macOS user ID of their peer. The browser checks the agent setting and excludes private windows.

| Module | Role |
|---|---|
| `Sources/ArcusisBrowser` | Windows, sidebar, Spaces, Library, settings, Nativ and permission prompts. |
| `Sources/BrowserCore` | Platform-independent models for sessions, profiles, workspaces, search, clean links and updates. |
| `Sources/ChromiumBridge` | Objective-C++ bridge between Swift and the Chromium framework. |
| `Sources/Shaar` | The thin executable that starts the app. |
| `Sources/ShaarCLI`, `Sources/ShaarAgentProtocol` | The `shaar` command in the website download and its protocol for controlling the browser. |
| `Sources/ShaarEngineABI`, `Sources/ShaarEngineC` | Swift adapter for the engine's extension interface, and the C header of the engine interface for its contract tests. |
| `Sources/ChromiumBridgeVerification` | Test-only entry points into the engine bridge, used by the harness and tests. |
| `Sources/CSQLite` | Module map for the system SQLite library. |
| `Sources/ShaarVerification` | Verification harness for engine probes; built separately and never distributed. |

Design notes live in the [Notebook](Notebook/_INDEX_Main.md), starting with [Browser Architecture](Notebook/Architecture/Browser_Architecture.md) and the [Engine Interop Boundary](Notebook/Engine/Engine_Interop_Boundary.md).

## Testing

```sh
swift test                                                  # unit and integration tests
swift format lint --strict --recursive Package.swift Sources Tests
.venv/bin/python scripts/test-python.py                     # script and release tooling tests
bash scripts/test-engine.sh                                 # real-engine probes (initial and restart)
.venv/bin/python scripts/test-python.py --pattern test_hooks # one Python test module
```

Every pull request that changes code runs the same checks on GitHub-hosted runners, including the engine probes against the pinned Chromium build, a release bundle build and visual captures. Documentation-only changes skip the native build and tests. See [Test Coverage](Notebook/Verification/Test_Coverage.md) and the [Verification Harness](Notebook/Verification/Verification_Harness.md).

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

Explore the [Shaar project](https://github.com/orgs/arcusis/projects/13) by timeline, status, area or release.

[Roadmap](https://github.com/orgs/arcusis/projects/13/views/1) ·
[Board by Status](https://github.com/orgs/arcusis/projects/13/views/2) ·
[By Area](https://github.com/orgs/arcusis/projects/13/views/3) ·
[All Releases](https://github.com/orgs/arcusis/projects/13/views/4)

Planned work is grouped into [milestones](https://github.com/arcusis/shaar/milestones). Release dates depend on testing.

- [Shaar 0.3.7](https://github.com/arcusis/shaar/milestone/10) tracks the work in this release.
- [Mac App Store 1.0](https://github.com/arcusis/shaar/milestone/8) is the edition for the Mac App Store.
- [Later](https://github.com/arcusis/shaar/milestone/9) holds work without a version.

## Contributing

Ask questions, suggest ideas or share your setup in [GitHub Discussions](https://github.com/arcusis/shaar/discussions). See [Support](.github/SUPPORT.md) for help reporting a problem.

Read [CONTRIBUTING.md](CONTRIBUTING.md) for the build, test and commit conventions, and the [Code of Conduct](CODE_OF_CONDUCT.md). A good place to start is the list of [open issues](https://github.com/arcusis/shaar/issues).

## Security

Please report vulnerabilities privately through [GitHub Security Advisories](https://github.com/arcusis/shaar/security/advisories/new), not public issues. See [SECURITY.md](SECURITY.md).

## Credits

Shaar (Hebrew שער) means “gateway”. Shaar is built on [Chromium](https://www.chromium.org). Its design draws inspiration from [Arc](https://arc.net). Shaar is independent of The Browser Company.

Choose **Shaar → About Shaar → Acknowledgements** to read bundled licenses offline. See [project credits](CREDITS.md), [NOTICE](NOTICE) and [third-party notices](THIRD_PARTY_NOTICES.md) for sources and license details.

## License

Shaar is licensed under the [Mozilla Public License 2.0](LICENSE).
Copyright © 2026 Arcusis LTD.

<div align="center">
<br>
<img src="Branding/shaar-logo.svg" alt="Shaar logo" width="56">
</div>
