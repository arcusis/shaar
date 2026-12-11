// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { commandInterfaceName, release, repository, type SitePage } from "./content";

const figureDimensions: Record<string, [width: number, height: number]> = {
  "spaces.webp": [1440, 960],
  "profiles.webp": [900, 732],
  "command-t.webp": [1440, 960],
  "hebrew-window.webp": [1440, 960],
  "web-store-bitwarden-consent.webp": [436, 335],
  "extensions.webp": [1440, 960],
  "picture-in-picture.webp": [356, 200],
  "permission-camera-mic-location.webp": [416, 342],
  "site-controls.webp": [1440, 960],
  "https-first-warning.webp": [1440, 960],
  "sleeping-tabs-settings.webp": [900, 732],
  "private-window-light.webp": [1100, 720],
};

function figure(file: string, alt: string, caption: string): string {
  const dimensions = figureDimensions[file];
  const size = dimensions ? ` width="${dimensions[0]}" height="${dimensions[1]}"` : "";
  return `<figure class="handbook-figure"><img src="/assets/screens/${file}"${size} alt="${alt}" loading="lazy" decoding="async"><figcaption>${caption}</figcaption></figure>`;
}

export function handbookPage(): SitePage {
  return {
    path: "/handbook/",
    title: "Handbook",
    heading: "Shaar Handbook",
    description: `Everything you need to use Shaar ${release.version} as your daily Mac browser — Spaces, profiles, keyboard shortcuts, extensions, smart Mini windows, media, and privacy.`,
    body: `<nav class="handbook-toc" aria-label="Handbook sections">
        <p class="handbook-toc-title">On this page</p>
        <ol>
          <li><a href="#spaces-and-profiles">Spaces &amp; profiles</a></li>
          <li><a href="#keyboard-and-nativ">Keyboard shortcuts &amp; ${commandInterfaceName}</a></li>
          <li><a href="#extensions-and-passkeys">Extensions, Global Extensions &amp; passkeys</a></li>
          <li><a href="#smart-mini-windows">Smart Mini windows for CLI &amp; OAuth links</a></li>
          <li><a href="#media-meetings-pip">Media, meetings, fullscreen &amp; smart PiP</a></li>
          <li><a href="#privacy-and-devtools">Privacy, site controls &amp; developer tools</a></li>
        </ol>
      </nav>

      <h2 id="spaces-and-profiles">1. Spaces &amp; profiles</h2>
      <p><strong>Spaces</strong> organize your sidebar into focused contexts — work, personal, research, or client projects — each with its own tabs, pinned items, folders, theme color, and monochrome vector icon (including Faith symbols and the Israeli flag).</p>
      <p><strong>Profiles</strong> isolate browser storage underneath Spaces: cookies, logins, history, downloads, and extension storage stay completely separate per profile. Connect a Google, Microsoft (personal or Business / Entra ID), or Apple account during profile setup so Gmail, Calendar, Outlook, Teams, and Drive open signed in across every Space using that profile.</p>
      ${figure("spaces.webp", "Library Spaces overview showing each Space in its theme color", "Library → Spaces displays every Space in its theme color with quick switching.")}
      ${figure("profiles.webp", "Profile settings showing theme color, search engine, Spaces, and connected accounts", "Settings → Profiles lets you assign Spaces, search engines, download folders, and connected accounts per profile.")}

      <h2 id="keyboard-and-nativ">2. Keyboard shortcuts &amp; ${commandInterfaceName}</h2>
      <p>Press <code>⌘T</code> anywhere to open <strong>${commandInterfaceName}</strong>, Shaar's keyboard-first launcher. Search open tabs, favorites, history, bookmarks, and browser commands from one bar. Use <code>⇧⌘C</code> to copy a clean link stripped of tracking parameters (<code>utm_*</code>, <code>fbclid</code>, <code>gclid</code>, X share codes) while preserving useful parameters like YouTube timestamps, or <code>⌥⇧⌘C</code> to copy structured page context for AI tools.</p>
      <p>All letter shortcuts resolve against your ASCII-capable layout, so <code>⌘C</code>, <code>⌘V</code>, <code>⌘T</code>, <code>⌘L</code>, and <code>⌘W</code> continue working seamlessly when typing in Hebrew or other non-Latin layouts.</p>
      ${figure("command-t.webp", "Nativ command bar open over a Shaar browsing Space", "Nativ (⌘T) searches tabs, history, bookmarks, and browser actions without leaving the keyboard.")}
      <table class="handbook-shortcuts">
        <thead><tr><th>Action</th><th>Shortcut</th></tr></thead>
        <tbody>
          <tr><td>Open ${commandInterfaceName} launcher / new tab</td><td><code>⌘T</code></td></tr>
          <tr><td>Focus address bar</td><td><code>⌘L</code></td></tr>
          <tr><td>Copy clean page URL</td><td><code>⇧⌘C</code></td></tr>
          <tr><td>Copy for AI</td><td><code>⌥⇧⌘C</code></td></tr>
          <tr><td>Open link in background tab</td><td><code>⌘</code> + Click</td></tr>
          <tr><td>Switch Space left / right</td><td><code>⌃⌥[</code> / <code>⌃⌥]</code></td></tr>
          <tr><td>Toggle sidebar</td><td><code>⌘S</code></td></tr>
          <tr><td>Stop loading page</td><td><code>⌘.</code></td></tr>
          <tr><td>Zoom in / out / reset</td><td><code>⌘+</code> / <code>⌘-</code> / <code>⌘0</code></td></tr>
          <tr><td>Open Developer Tools</td><td><code>F12</code> or <code>⌥⌘I</code></td></tr>
        </tbody>
      </table>
      ${figure("hebrew-window.webp", "Shaar running with Hebrew right-to-left interface layout", "Full Hebrew and right-to-left support across windows, sidebar, settings, and sheets.")}

      <h2 id="extensions-and-passkeys">3. Extensions, Global Extensions &amp; passkeys</h2>
      <p>Install extensions directly from the Chrome Web Store through Shaar's native consent sheet. Extension popups dock in a right-hand <strong>side drawer</strong> that stays open when you switch apps — handy when copying a 2FA code from Apple Passwords or an authenticator app.</p>
      <p><strong>Global Extensions:</strong> Installing a Chrome Web Store extension in one regular profile automatically syncs it across your other regular profiles, while keeping each profile's extension storage isolated. Toggle any extension on or off per profile in <strong>Settings → Profiles → Extensions</strong>.</p>
      <p><strong>Password managers &amp; passkeys:</strong> Chromium's built-in password manager bubbles are turned off so they never fight third-party managers like Bitwarden. Bitwarden's own passkey prompts open directly without being blocked, and Apple Passkeys dialogs stay responsive when choosing “Try another way.”</p>
      ${figure("web-store-bitwarden-consent.webp", "Native Shaar consent sheet when installing Bitwarden from the Chrome Web Store", "Shaar shows requested permissions in a native consent sheet before installing any extension.")}
      ${figure("extensions.webp", "Extensions management view in Shaar profile settings", "Manage installed extensions and per-profile toggles from Settings → Profiles.")}

      <h2 id="smart-mini-windows">4. Smart Mini windows for CLI &amp; OAuth links</h2>
      <p>When you click a link in another app — or authenticate a CLI tool or MCP server from your terminal — Shaar opens a lightweight <strong>Mini window</strong> and automatically picks the right Space and profile:</p>
      <ul>
        <li><strong>Account &amp; workspace hints:</strong> Inspects OAuth parameters such as <code>login_hint</code>, <code>email</code>, <code>hd</code> (Google Workspace), and <code>domain_hint</code> / Microsoft Entra tenant paths and matches them to your connected profile accounts.</li>
        <li><strong>Site ownership:</strong> If a link's host (or OAuth <code>redirect_uri</code> / <code>continue</code> target) lives uniquely in one Space's favorites or open tabs, Shaar routes straight there.</li>
        <li><strong>Remembered switches:</strong> Switching the profile picker inside a Mini window remembers that host → Space preference for next time.</li>
      </ul>

      <h2 id="media-meetings-pip">5. Media, meetings, fullscreen &amp; smart PiP</h2>
      <p>Shaar includes authenticated <strong>Widevine DRM</strong> for streaming services, native <strong>HTML5 fullscreen video</strong> (hiding the sidebar and chrome edge-to-edge on X.com, YouTube, and other players), and smart automatic <strong>Picture-in-Picture</strong>:</p>
      <ul>
        <li><strong>Multi-screen aware:</strong> Switching to another app on a second monitor keeps your video in place instead of popping out PiP while Shaar is still visible.</li>
        <li><strong>Meetings &amp; tabs:</strong> Leaving a tab or covering Shaar pops out playing videos and active Google Meet / Microsoft Teams calls automatically.</li>
        <li><strong>Sticky mic &amp; camera permissions:</strong> Clicking Allow once in Google Meet or Microsoft Teams persists the permission for that profile so you never hit a repeated Allow loop.</li>
      </ul>
      ${figure("picture-in-picture.webp", "Floating Picture-in-Picture video window with native Shaar controls", "Automatic Picture-in-Picture keeps videos and active meetings in view when you switch tabs or Spaces.")}
      ${figure("permission-camera-mic-location.webp", "Native Shaar website permission sheet for camera, microphone, and location", "Camera, microphone, location, notifications, and MIDI requests use one consistent native consent sheet.")}

      <h2 id="privacy-and-devtools">6. Privacy, site controls &amp; developer tools</h2>
      <p>Click the site controls button in the address bar to inspect HTTPS status, adjust per-site permissions (camera, microphone, location, pop-ups, auto-PiP), or clear cookies and storage for a single site. Shaar tries HTTPS first and warns before loading an insecure public page.</p>
      <p>Inactive tabs can sleep automatically to save memory (configurable per profile in Settings, with pinned, active, and playing tabs always kept awake). Press <code>F12</code> or <code>⌥⌘I</code> for full Chromium Developer Tools, or use Shaar's built-in Inspector with <strong>Copy for AI</strong> to capture clean element context.</p>
      ${figure("site-controls.webp", "Shaar site controls popover showing permissions and data controls", "Adjust per-site permissions and clear site storage from the address bar.")}
      ${figure("https-first-warning.webp", "HTTPS-first warning before opening an unencrypted public website", "HTTPS-first warns before loading public pages over plain HTTP.")}
      ${figure("sleeping-tabs-settings.webp", "Sleeping tabs configuration in Shaar Settings", "Configure inactive tab sleep timers and always-awake sites per profile.")}
      ${figure("private-window-light.webp", "Shaar private browsing window in light appearance", "Private windows keep cookies, history, and permissions isolated for the session.")}

      <div class="related-links">
        <a href="/download/">Download Shaar ${release.version} ↗</a>
        <a href="/changelog/">Read ${release.version} changelog ↗</a>
        <a href="/verification/">Security &amp; verification ↗</a>
        <a href="${repository}/issues">Report an issue ↗</a>
      </div>`,
  };
}
