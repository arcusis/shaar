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
const version = "0.3.5";
export const release = {
  version,
  url: `${repository}/releases/tag/v${version}`,
  dmg: {
    url: `${repository}/releases/download/v${version}/Shaar_${version}_aarch64.dmg`,
    size: "178 MB",
    sha256: "0b44e4cd02b57aee5f5980f07ab47ceb36869da727da2961b6ef87cf7b7395f5",
  },
  zip: {
    url: `${repository}/releases/download/v${version}/Shaar-${version}-macos.zip`,
    size: "164 MB",
    sha256: "33efae4bf4e4805162460b399688abb68d069c107f890d6e0aa90a0ef4b6e12b",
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
    "AI agents such as Claude Code and Codex can use Shaar when you turn this on in Settings > AI Agents. A tab in use has a sign in the sidebar, and you can stop the agent there.",
    "Shaar is much faster with many tabs. In our test with 3,000 tabs in 30 Spaces, it starts and shows your page in 1.7 seconds instead of 15.5.",
    "Websites stay in full screen until you leave it. Before, many video players dropped out by themselves.",
    "A floating video stays visible on another desktop and above an app in full screen, and it closes when you come back to its page.",
    "Some websites with protected video open in the web engine of macOS, which can play such video. We cannot promise that every video plays there, and extensions do not work on these pages.",
    "Video and voice calls can use a direct connection, and you can share a tab with its sound, a window or the entire screen.",
    "Popup windows open at the size that the website asks for and no longer turn blank. Shift-click and Open Link in New Window open a new window.",
    "When you close a window or quit, a page with unsaved changes can ask before it closes.",
    "Shaar opens web pages and PDF files from your Mac: with File > Open File…, from Finder, or when you drop a file on a page. Printing a PDF prints the whole document.",
    "Permission questions have a Block button, and Not now lets the site ask again later. Shaar also asks before a website connects to an app on your Mac or to devices on your local network.",
    "One click is enough beside the open address panel and in the other pane of Split View. Letters that you type right after Command-T arrive in the panel.",
    "In Library > Spaces, you can drag tabs and folders to another Space of the same profile, and put your Spaces in another order.",
    "Clear History deletes the history and the closed tabs of the profile. Clear Cache and Clear Site Data also work while no page is open.",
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
