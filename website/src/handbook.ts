// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import {
  appStore,
  commandInterfaceName,
  passkeyNotice,
  release,
  repository,
  type SitePage,
} from "./content";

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
    description: `Learn how to use Spaces, profiles, split view, keyboard shortcuts, extensions, Mini windows, media, privacy controls and AI agents in Shaar ${release.version}.`,
    body: `<nav class="handbook-toc" aria-label="Handbook sections">
        <p class="handbook-toc-title">On this page</p>
        <ol>
          <li><a href="#spaces-and-profiles">Spaces &amp; profiles</a></li>
          <li><a href="#keyboard-and-nativ">Keyboard shortcuts &amp; ${commandInterfaceName}</a></li>
          <li><a href="#extensions-and-passkeys">Extensions, Global Extensions &amp; passkeys</a></li>
          <li><a href="#smart-mini-windows">Smart Mini windows for CLI &amp; OAuth links</a></li>
          <li><a href="#media-meetings-pip">Media, meetings, fullscreen &amp; smart PiP</a></li>
          <li><a href="#privacy-and-devtools">Privacy, site controls &amp; developer tools</a></li>
          <li><a href="#ai-agents">AI agents (CLI &amp; MCP)</a></li>
        </ol>
      </nav>

      <h2 id="spaces-and-profiles">1. Spaces &amp; profiles</h2>
      <p>Use a <strong>Space</strong> for each project. Each Space has its own sidebar with tabs, pinned items and folders. Choose a color and a monochrome icon to recognize it at a glance. The icon picker includes faith symbols and the Israeli flag.</p>
      <p>Use separate <strong>profiles</strong> when you need different sign-ins. Each profile has its own cookies, browsing history, download list and extension data. Spaces that share a profile also share its sign-ins for sites like Gmail, Calendar, Drive, Outlook and Teams.</p>
      <p>During profile setup you can connect a Google, Microsoft or Apple account. For Microsoft, you can use a personal account or a work or school account through Entra ID. Choose a download folder for each profile in Settings → Profiles.</p>
      ${figure("spaces.webp", "Shaar window showing the Hasbara site, pinned tab, and sidebar", "A Shaar browsing window with a pinned Hasbara tab and sidebar.")}
      ${figure("profiles.webp", "Settings showing the Work profile, theme color, search engine, download folder, and Spaces", "Settings → Profiles shows profile appearance, search, downloads, and assigned Spaces.")}

      <h3 id="split-view">Split view</h3>
      <p>Choose <strong>Tabs → Split View</strong> or press <code>⌃⇧=</code> to open the tab you used last beside the current one. Use <strong>New Tab to the Right</strong> or <strong>New Tab Below</strong> in a pane's menu to add more panes, and <strong>Separate from Split</strong> to move a tab back to the sidebar. A click inside a pane makes it the active one; in fullscreen only the selected pane fills the screen.</p>

      <h2 id="keyboard-and-nativ">2. Keyboard shortcuts &amp; ${commandInterfaceName}</h2>
      <p>Press <code>⌘T</code> anywhere to open <strong>${commandInterfaceName}</strong>, Shaar's keyboard-first launcher. Search open tabs, favorites, history, bookmarks, and browser commands from one bar. Use <code>⇧⌘C</code> to copy a clean link stripped of tracking parameters (<code>utm_*</code>, <code>fbclid</code>, <code>gclid</code>, X share codes) while preserving useful parameters like YouTube timestamps, or <code>⌥⇧⌘C</code> to copy structured page context for AI tools.</p>
      <p>All letter shortcuts resolve against your ASCII-capable layout, so <code>⌘C</code>, <code>⌘V</code>, <code>⌘T</code>, <code>⌘L</code>, and <code>⌘W</code> keep working when typing in Hebrew or other non-Latin layouts.</p>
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
          <tr><td>Split view</td><td><code>⌃⇧=</code></td></tr>
          <tr><td>Toggle sidebar</td><td><code>⌘S</code></td></tr>
          <tr><td>Stop loading page</td><td><code>⌘.</code></td></tr>
          <tr><td>Zoom in / out / reset</td><td><code>⌘+</code> / <code>⌘-</code> / <code>⌘0</code></td></tr>
          <tr><td>Open Developer Tools</td><td><code>F12</code> or <code>⌥⌘I</code></td></tr>
        </tbody>
      </table>
      ${figure("hebrew-window.webp", "Shaar running with Hebrew right-to-left interface layout", "Full Hebrew and right-to-left support across windows, sidebar, settings, and sheets.")}

      <h2 id="extensions-and-passkeys">3. Extensions, Global Extensions &amp; passkeys</h2>
      <p><strong>Mac App Store edition:</strong> ${appStore.note} This section describes the download from this website.</p>
      <p>Install extensions directly from the Chrome Web Store through Shaar's native consent sheet. Extension popups dock in a right-hand <strong>side drawer</strong> that stays open when you switch apps — handy when copying a 2FA code from Apple Passwords or an authenticator app.</p>
      <p>Each profile keeps its own extensions and extension data. In <strong>Settings → Extensions</strong>, <strong>Make Global</strong> turns a Chrome Web Store extension into a <strong>Global Extension</strong>: it is installed in every profile, keeps one toolbar pin order, and shares its sign-in, so you sign in to a password manager or VPN extension once. <strong>Make Profile-Only</strong> turns it back into a per-profile extension and keeps the sign-in in each profile that has it. Private windows keep their own extension storage.</p>
      <p>Shaar turns off Chromium’s built-in password prompts so they don’t interrupt your <strong>password manager</strong>. ${passkeyNotice}</p>
      ${figure("web-store-bitwarden-consent.webp", "Native Shaar consent sheet when installing Bitwarden from the Chrome Web Store", "Shaar shows requested permissions in a native consent sheet before installing any extension.")}
      ${figure("extensions.webp", "Shaar window showing arcusis.com and extension icons in the toolbar", "A Shaar browsing window with extension icons beside the address bar.")}

      <h2 id="smart-mini-windows">4. Smart Mini windows for CLI &amp; OAuth links</h2>
      <p>When you follow a link from another app or sign in to a CLI tool or MCP server, Shaar can open a <strong>Mini window</strong>. Shaar looks for a matching Space and profile. If it can’t identify a single match, it uses the last active Space.</p>
      <ul>
        <li>Shaar can match <strong>account and workspace hints</strong> to connected accounts. Those hints include OAuth parameters such as <code>login_hint</code>, <code>email</code>, <code>hd</code> (Google Workspace), <code>domain_hint</code> and Microsoft Entra tenant paths.</li>
        <li>If only one Space has the <strong>site</strong> in its favorites or open tabs, Shaar can use that Space. This also works for OAuth <code>redirect_uri</code> and <code>continue</code> targets.</li>
        <li>Choose another Space with the <strong>profile picker</strong> in a Mini window and Shaar remembers your choice for that host.</li>
      </ul>

      <h2 id="media-meetings-pip">5. Media, meetings, fullscreen &amp; smart PiP</h2>
      <p>In <strong>HTML5 fullscreen video</strong>, the sidebar and toolbar disappear so the player fills the screen.</p>
      <ul>
        <li>Leaving a tab or covering Shaar can open <strong>Picture-in-Picture</strong> for playing videos and active Google Meet or Microsoft Teams calls.</li>
        <li>When Shaar remains visible on another monitor, switching apps can leave the video in place.</li>
        <li>Shaar remembers <strong>camera and microphone permissions</strong> for Meet and Teams for each profile.</li>
      </ul>
      ${figure("picture-in-picture.webp", "Floating Picture-in-Picture video window with native Shaar controls", "Automatic Picture-in-Picture keeps videos and active meetings in view when you switch tabs or Spaces.")}
      ${figure("permission-camera-mic-location.webp", "Native Shaar website permission sheet for camera, microphone, and location", "Camera, microphone, location, notifications, and MIDI requests use one consistent native consent sheet.")}

      <h2 id="privacy-and-devtools">6. Privacy, site controls &amp; developer tools</h2>
      <p>Click the site controls button in the address bar to inspect HTTPS status, adjust per-site permissions (camera, microphone, location, pop-ups, auto-PiP), or clear cookies and storage for a single site. Shaar tries HTTPS first and warns before loading an insecure public page.</p>
      <p>Inactive tabs can sleep automatically to save memory. In Settings → General, choose an inactivity timeout and sites that should stay awake. Shaar keeps pinned and visible tabs awake, along with tabs that have unsaved form input or use audio, camera, microphone, or screen capture. Press <code>F12</code> or <code>⌥⌘I</code> for full Chromium Developer Tools, or use Shaar's built-in Inspector with <strong>Copy for AI</strong> to capture clean element context.</p>
      ${figure("site-controls.webp", "Shaar site controls popover showing permissions and data controls", "Adjust per-site permissions and clear site storage from the address bar.")}
      ${figure("https-first-warning.webp", "HTTPS-first warning before opening an unencrypted public website", "HTTPS-first warns before loading public pages over plain HTTP.")}
      ${figure("sleeping-tabs-settings.webp", "General settings showing inactive-tab timeout and sites that never sleep", "Settings → General controls inactive-tab timeout and sites that stay awake.")}
      ${figure("private-window-light.webp", "Shaar private browsing window in light appearance", "Private windows in the same profile share temporary site data until you close the last one. Downloaded files stay on your Mac.")}

      <h2 id="ai-agents">7. AI agents (CLI &amp; MCP)</h2>
      <p><strong>Mac App Store edition:</strong> AI agents are available only in Developer ID builds of the Website Download Edition with an updated engine (ABI 28+).</p>
      <p>Shaar includes a local <code>shaar</code> CLI and Model Context Protocol (MCP) server so coding assistants and other AI tools on your Mac can inspect and interact with pages in your signed-in profiles. Move Shaar to Applications before opening <strong>Settings → AI agents</strong> to add or remove the <code>shaar</code> command on your <code>PATH</code>.</p>
      <ul>
        <li><strong>Per-profile opt-in and approval:</strong> AI agent access is off by default for every profile and is never available in private windows. Turn it on for a specific profile in <strong>Settings → AI agents</strong>. Unapproved local tools can only query <code>status</code> and <code>profiles</code> (which return no disabled profiles or connected accounts); approval per <code>(agent, profile)</code> pair is required before profile-scoped commands can run. The bundled <code>shaar</code> CLI defaults to <strong>Until Shaar quits</strong> (<code>untilQuit</code>, stored in memory only) unless switched to <strong>Always</strong>; arbitrary terminal apps, shells, interpreters, Apple platform binaries, and unsigned tools stay <strong>Until Shaar quits</strong> only, whereas verified signed desktop <code>.app</code> bundles default to <strong>Always</strong>.</li>
        <li><strong>Permission levels:</strong> Choose <strong>Read only</strong> (inspect pages, snapshots and screenshots without modifying pages), <strong>Ask before sensitive actions</strong> (the default: lets the agent interact with pages while asking you before sensitive actions) or <strong>Full control</strong> (allows interaction without confirmation prompts while still enforcing hard safety refusals: private windows, password, OTP and payment card inputs, restricted URLs and files, and dangerous downloads).</li>
        <li><strong>Dedicated agent window:</strong> Agent work runs in a dedicated window with a visible banner showing the active agent and profile, plus a <strong>Stop</strong> button to end the session immediately.</li>
        <li><strong>MCP server:</strong> Point MCP-compatible clients at <code>shaar mcp</code>. Pass <code>--profile &lt;selector&gt;</code> (profile name, UUID, or connected account email once approved) to bind the server to a specific profile, or <code>--read-only</code> to restrict the session to read-only tools regardless of the agent's approval level.</li>
      </ul>
      <aside class="callout"><h3>Known limits</h3><p>In <strong>Ask before sensitive actions</strong> mode, Shaar tries to catch sensitive actions before they run, but it cannot recognize every send, purchase or destructive button on every website. Approvals also rely on same-user local process checks, so other software running under the same macOS user account could imitate an approved agent.</p></aside>

      <div class="related-links">
        <a href="/download/">Download Shaar ${release.version} ↗</a>
        <a href="/changelog/">Read ${release.version} changelog ↗</a>
        <a href="/verification/">Security &amp; verification ↗</a>
        <a href="${repository}/issues">Report an issue ↗</a>
      </div>`,
  };
}
