// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

export const repository = "https://github.com/arcusis/shaar";
export const siteOrigin = "https://shaar.arcusis.com";
export const appcast = "https://arcusis.github.io/shaar/appcast.xml";
export const commandInterfaceName = "Nativ";

// Current public release. Asset names follow scripts/release_feed.py: Shaar_<version>_aarch64.dmg and Shaar-<version>-macos.zip.
export const release = {
  version: "0.3.0",
  url: `${repository}/releases/tag/v0.3.0`,
  dmg: `${repository}/releases/download/v0.3.0/Shaar_0.3.0_aarch64.dmg`,
  zip: `${repository}/releases/download/v0.3.0/Shaar-0.3.0-macos.zip`,
};

// Release-note groups for the current public beta. The download itself is `release`.
export const upcomingRelease = {
  version: "0.3.0",
  highlights: [
    "Global Extensions across profiles: install a Chrome Web Store extension once and Shaar installs it across your regular profiles automatically, with per-profile on/off toggles in Settings and isolated storage per profile.",
    "Extensions now open in a docked right-hand side drawer that stays open when you switch apps, with reliable clicks in Bitwarden and other extensions, proper permission popups, and no crash when an extension closes its own popup.",
    "Bitwarden passkey prompts open directly without being blocked, Chromium's built-in password bubbles are turned off so they stop competing with your password manager, and Apple Passkeys stay responsive when choosing 'Try another way.'",
    "Keyboard shortcuts fixed across web pages, DevTools, extension drawers, and sign-in sheets (Cmd+C/V/X/A/Z, Cmd+Shift+= Zoom In, Cmd+. Stop Loading), plus full support for letter shortcuts under Hebrew keyboard layouts and no post-launch dead-click window.",
    "Smart Mini window routing can use account/domain hints, unique site ownership, and remembered profile switches to choose a Space for external CLI, MCP, and OAuth login links. Without a unique match, Shaar uses the last active Space.",
    "HTML5 fullscreen video now hides the sidebar and top chrome cleanly and enters/exits macOS native fullscreen on X.com, YouTube, and other video players.",
    "Automatic Picture-in-Picture now supports active Google Meet and Microsoft Teams calls when you leave the tab, and stays out of your way on multi-monitor setups when Shaar is still visible on another screen.",
    "Cmd+Click opens links in background tabs without stealing focus from your current page.",
    "Fixed the repeated Allow permission loop for microphone and camera in Google Meet and Microsoft Teams, and fixed OAuth sign-in popups (such as 'Sign in with Google' on ClickUp) opening off-screen.",
    "Fixed Microsoft Business profile sign-in on copilot.cloud.microsoft and Fluent UI account pages.",
    "Sharper sidebar tab contrast and Arc-style alignment, new custom monochrome vector icons for Faith symbols and the Israeli flag, and redesigned site alert sheets with favicons.",
    "Authenticated Widevine DRM support for streaming sites, reliable Copy for AI on large pages, and cleaner launch animation and profile deletion.",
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
        "Global Extensions sync Chrome Web Store installs across regular profiles with per-profile toggles.",
        "Docked right-hand extension drawer stays open while you switch apps.",
        "Bitwarden passkeys and Apple Passkeys work cleanly without Chromium password bubble interference.",
        "Google, Microsoft (personal & Business / Entra ID), and Apple account onboarding.",
      ],
    },
    {
      heading: "Media, meetings & performance",
      items: [
        "Authenticated Widevine DRM and native edge-to-edge HTML5 fullscreen video.",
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
