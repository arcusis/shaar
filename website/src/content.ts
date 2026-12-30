// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

export const repository = "https://github.com/arcusis/shaar";
export const siteOrigin = "https://shaar.arcusis.com";
// The company that makes Shaar. The identifier is meant to be the same in the structured data of every
// Arcusis website, so that search engines see one organization and not one for each site.
export const arcusisUrl = "https://arcusis.com/";
export const organizationId = `${arcusisUrl}#organization`;
export const appcast = "https://arcusis.github.io/shaar/appcast.xml";
export const commandInterfaceName = "Nativ";

// Current public release. Asset names follow scripts/release_feed.py: Shaar_<version>_aarch64.dmg and Shaar-<version>-macos.zip.
// Sizes and sums are those that GitHub shows for the files of the release.
const version = "0.3.7";
export const release = {
  version,
  url: `${repository}/releases/tag/v${version}`,
  dmg: {
    url: `${repository}/releases/download/v${version}/Shaar_${version}_aarch64.dmg`,
    size: "178 MB",
    sha256: "b514f435556f84575760493ac3981ca830a4e038f7003a2b27dac247339be391",
  },
  zip: {
    url: `${repository}/releases/download/v${version}/Shaar-${version}-macos.zip`,
    size: "166 MB",
    sha256: "97242a89b28a75c05e64e476b65325a274a2fffc64f30ee8b5caeb60e4093eea",
  },
};

// Mac App Store status. Apple's App Store badge may only link to a live app, so the site shows
// plain text until App Review approves Shaar; then this becomes the official badge and app link.
export const appStore = {
  label: "Coming soon to the Mac App Store",
  note: "The Mac App Store edition is in App Review. It runs in the App Sandbox and updates through the App Store; extensions and passkeys come to it in later updates.",
};

export const streamingNotice = `Shaar ${release.version} does not include Google Widevine. Some protected audio and video may not play.`;
export const passkeyNotice = `The Bitwarden extension can open its own passkey prompt. Shaar ${release.version} does not support passkeys from iCloud Keychain.`;

// Release-note groups for the current public beta. The download itself is `release`.
export const releaseNotes = {
  highlights: [
    "Shaar shows your windows right away without the startup animation or sound. In our tests, windows with 100 and with 300 tabs closed in less than half a second.",
    "Search in Settings with Command-F in English or Hebrew. Setup now has four short steps, and you can skip each of them.",
    "One import for six browsers: choose File > Import from Another Browser… for Arc, Chrome, Safari, Firefox, Edge or Brave. History from Arc now comes along too.",
    "Undo Import also works while history is still being copied, and keeps history that was already in an existing profile. If a history import was interrupted, Shaar tells you at the next start and skips visits you already have when you import again.",
    "Share a page from the toolbar or File > Share Page…. Shaar removes known tracking parts from the link first.",
    "Select a download in Downloads and press Space for Quick Look, or read bundled licenses offline under Shaar > About Shaar > Acknowledgements.",
    "VoiceOver reads both sides of a Split View, reports when a tab plays sound, announces whether a folder is open or closed, and reads dates, filters and the calendar in History.",
    "In Hebrew, web addresses and keyboard shortcuts keep their order inside Hebrew text.",
    "When a website asks to open another app such as Mail or Zoom, Return no longer opens it; click Open Once instead. Local addresses (localhost, 127.0.0.1, .local and .test) open with http unless you type https:// in front.",
    "Private windows have a newer list of trackers to block, and the address bar no longer completes an address to another website whose name only starts the same way.",
    "An AI agent connected in Settings > AI Agents can now also work with folders inside folders, profiles and some settings, run several steps with one command, and read only what changed on a page.",
    "For developers: press Command-T to see local servers running on your Mac under Local Servers, and see an error count in the corner of local pages (click-to-open works on macOS 27; on macOS 26 open Console in View > Inspect Element). View > Inspect Element also adds Storage and visual overlays for overflow and Tab key order.",
    "A tab with a page from a server on your Mac no longer goes to sleep.",
    "Repaired: sign-in windows keep keyboard focus across redirects, Escape closes the address panel with one press, interrupted Space swipes no longer get stuck, and slow or unresponsive pages get more time or ask before closing.",
    "macOS 27 keeps other apps out of the data of browsers such as Chrome, Edge and Firefox. Shaar then shows what you can do: choose the folder, or allow Shaar in System Settings, Privacy & Security, Files & Folders. You can also choose a bookmarks file that you exported in the other browser.",
    "Private windows do not offer websites the camera, the microphone or screen sharing.",
    streamingNotice,
  ],
  tour: [
    {
      heading: "Everyday browsing",
      items: [
        "Spaces and isolated profiles keep tabs, themes, and accounts cleanly separated.",
        "Command-T (Nativ) searches tabs, history, bookmarks, and browser actions; Cmd+Click opens background tabs.",
        "Smart Mini windows can use account hints, site ownership, and remembered switches to choose a Space for external CLI, MCP, and OAuth links.",
        "Full Hebrew and right-to-left layouts plus ASCII-aware keyboard shortcuts.",
      ],
    },
    {
      heading: "Extensions & accounts",
      items: [
        "An extension that you use in all profiles has one place in the toolbar and one sign-in.",
        "Docked right-hand extension drawer stays open while you switch apps.",
        passkeyNotice,
        "Google, Microsoft (personal & Business / Entra ID), and Apple account onboarding.",
      ],
    },
    {
      heading: "Media, meetings & performance",
      items: [
        "Native fullscreen video hides the sidebar and toolbar.",
        "Smart multi-screen Picture-in-Picture for playing videos and active Meet/Teams calls.",
        "One-click sticky camera and microphone permissions for Google Meet and Microsoft Teams.",
        "Inactive tab sleeping with a configurable timeout and sites that stay awake.",
      ],
    },
    {
      heading: "Tools & trust",
      items: [
        "HTTPS-first warnings, per-site controls, and private windows.",
        "F12 / Option-Command-I opens Chromium Developer Tools with Shaar panels and Inspector Copy for AI.",
        "Redesigned native sheets for site alerts, permissions, downloads, and device choosers.",
        "Developer ID signed, Apple notarized, and updated via EdDSA-signed Sparkle releases.",
      ],
    },
  ],
};

export interface SitePage {
  path: string;
  title: string;
  description: string;
  heading: string;
  body: string;
}
