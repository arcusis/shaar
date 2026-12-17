// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

export const repository = "https://github.com/arcusis/shaar";
export const siteOrigin = "https://shaar.arcusis.com";
export const appcast = "https://arcusis.github.io/shaar/appcast.xml";
export const commandInterfaceName = "Nativ";

// Current public release. Asset names follow scripts/release_feed.py: Shaar_<version>_aarch64.dmg and Shaar-<version>-macos.zip.
const version = "0.3.3";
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
    "The page toolbar now sits in the title bar next to the window buttons, so a normal window has one row of controls and pages get more room.",
    "Extensions from the Chrome Web Store now update automatically. Shaar does not send cookies with these update checks.",
    "Shaar offers to save cards and addresses again in browser windows and mini windows, and you can turn the offers off in Settings. It still does not offer to save passwords.",
    "If you have more than one camera or microphone, the permission prompt lets you choose which one a site uses, and Shaar remembers the choice for each site.",
    "Links to a web+ address that a site registered and you allowed now open that site in Shaar.",
    "Importing from Safari keeps bookmark titles, and importing from Firefox no longer turns tags into duplicate bookmarks.",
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
