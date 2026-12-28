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
const version = "0.3.6";
export const release = {
  version,
  url: `${repository}/releases/tag/v${version}`,
  dmg: {
    url: `${repository}/releases/download/v${version}/Shaar_${version}_aarch64.dmg`,
    size: "180 MB",
    sha256: "1220e62a7f5d70e04da173a91e6fa644ff6834916b65709ff6ac2c148be0d842",
  },
  zip: {
    url: `${repository}/releases/download/v${version}/Shaar-${version}-macos.zip`,
    size: "166 MB",
    sha256: "41b25098d6df8c9950765f777c0e45a3e0900f12faabe14df7390655c0970fc3",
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

// Keep the preview separate from the signed downloads until GitHub publishes both assets.
export const releasePreview = {
  version: "0.3.7",
  groups: [
    {
      heading: "On your Mac",
      items: [
        "Engine 74 brings Chromium 157 to Apple silicon with profile-guided optimization (PGO) and ThinLTO.",
        "The sidebar, window resizing and Space switching target 120 Hz on supported displays. Shaar adjusts how many tabs it keeps awake to suit your Mac, from an 8 GB MacBook Air to a 128 GB Mac Studio.",
        "Opus Settings and onboarding give you a four-step setup and searchable settings. Press Command-F in Settings to jump to a control in English or Hebrew.",
        "Hebrew layouts follow right-to-left reading order while addresses and shortcuts stay readable. CoreSpotlight lets you find saved Spaces, Favorites and tabs in Spotlight. Private windows stay out of the index.",
      ],
    },
    {
      heading: "Next-generation F12 DevTools",
      items: [
        "Try API mocking to see how your app handles a timeout or a failed request. Use the Event Scrubber to trace what happened before the failure.",
        "Watch the Vitals HUD as the page loads. Turn on Visual Overlays to see what shifted or repainted, then compare phone, tablet and desktop layouts in Multi-Viewport.",
        "Inspect IndexedDB, caches and service workers for the current site in the Storage Cockpit.",
        "Edit a style in Inspector and review the Live CSS Diff. Send to Agent copies your changes, the selected element or a redacted bundle to the clipboard.",
      ],
    },
    {
      heading: "AI agent automation",
      items: [
        "Agents can batch actions and ask for just the changes since the last snapshot. Developers report 4.6–6× faster automation on selected workflows in development builds. Results vary by page and task.",
        "The goal is 100% coverage of regular browser controls through the CLI and MCP. Agents can manage nested folders, pinned tabs, profiles and supported settings. You choose whether to turn on access. Private windows remain off limits.",
      ],
    },
  ],
};

// Release-note groups for the current public beta. The download itself is `release`.
export const releaseNotes = {
  highlights: [
    "Come from Arc, Chrome, Firefox or Edge with your tabs, bookmarks and history. Shaar shows what it found before anything is copied, and you leave out what you do not want.",
    "History is now a page. Press Command-Y. You see the last year day by day, search it, and delete a page, a day or a whole website.",
    "Shaar now keeps history for one year instead of 90 days. You can choose 3 months or forever in Settings, Privacy & Security.",
    "In private windows, websites can now keep cookies and data until the last private window closes. You can block this in Settings, Privacy & Security.",
    "Private windows no longer have pinned tabs or Favorites. They have folders and Spaces.",
    "Give a pinned tab your own name. Choose Rename Tab… in its menu.",
    "Export your bookmarks to one file with Bookmarks > Export Bookmarks….",
    "Settings lists every extension once, and you choose for each profile whether it is on. The Extensions button shows large icons.",
    "If you let AI agents use Shaar, they can now open it, and keep your tabs, folders, Favorites and Spaces in order. A pointer shows where an agent works on the page you look at.",
    "Website notifications arrive again after you opened Privacy & Security in Settings.",
    "If a download is running when you quit, Shaar asks you first.",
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
