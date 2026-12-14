// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

export const repository = "https://github.com/arcusis/shaar";
export const siteOrigin = "https://shaar.arcusis.com";
export const appcast = "https://arcusis.github.io/shaar/appcast.xml";
export const commandInterfaceName = "Nativ";

// Current public release. Asset names follow scripts/release_feed.py: Shaar_<version>_aarch64.dmg and Shaar-<version>-macos.zip.
const version = "0.3.2";
export const release = {
  version,
  url: `${repository}/releases/tag/v${version}`,
  dmg: `${repository}/releases/download/v${version}/Shaar_${version}_aarch64.dmg`,
  zip: `${repository}/releases/download/v${version}/Shaar-${version}-macos.zip`,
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
    "Settings has a new Extensions tab. Make Global puts a Chrome Web Store extension in every profile with one toolbar pin order and one sign-in, so you sign in to a password manager or VPN extension once. Make Profile-Only turns it back into a per-profile extension.",
    "Each profile can connect one Google, one Microsoft and one Apple account. The first account you connect stays the profile's identity.",
    "Shaar keeps recent backups of your windows and tabs. After an unexpected quit, a banner offers to restore the previous session, and History > Restore Previous Session brings it back later. Restoring reopens only the tabs that were lost.",
    "Idle background tabs pause after five minutes to save energy and are put to sleep later as before. Pinned tabs, playing media, unsaved forms, downloads and sites you exclude keep running.",
    "Command-Shift-C removes more tracking parameters, including those added by Google, Meta, TikTok, Reddit, LinkedIn, Spotify and Amazon share links, while keeping the parts a page needs.",
    "Double-clicking the top of a window follows your macOS setting under Desktop & Dock: fill, zoom, minimize or do nothing.",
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
        "Global Extensions share one install, pin order and sign-in across every profile.",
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
