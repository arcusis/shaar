// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import {
  appStore,
  commandInterfaceName,
  passkeyNotice,
  release,
  releasePreview,
  repository,
  type SitePage,
} from "./content";
import { legalTable } from "./legal/shared";

// Half of the pixels of each file.
const figureDimensions: Record<string, [width: number, height: number]> = {
  "spaces.webp": [1440, 900],
  "profiles.webp": [900, 505],
  "command-t.webp": [1440, 900],
  "hebrew-window.webp": [1440, 900],
  "web-store-bitwarden-consent.webp": [436, 335],
  "extensions.webp": [1440, 900],
  "extensions-settings.webp": [900, 732],
  "picture-in-picture.webp": [356, 200],
  "permission-camera-mic-location.webp": [440, 367],
  "site-controls.webp": [318, 704],
  "https-first-warning.webp": [1222, 910],
  "sleeping-tabs-settings.webp": [900, 732],
  "private-window-light.webp": [1100, 720],
  "history.webp": [1440, 900],
  "import-gate.webp": [1440, 900],
};

const tallestFigure = 576;

// The largest size on the page, so that a picture has its place before it is loaded. Otherwise the
// pictures push away the chapter that an address such as /handbook/#ai-agents opens.
function figureSize(file: string): string {
  const dimensions = figureDimensions[file];
  if (!dimensions) return "";
  const [width, height] = dimensions;
  const scale = Math.min(2, tallestFigure / height);
  return ` width="${Math.round(width * scale)}" height="${Math.round(height * scale)}"`;
}

function figure(file: string, alt: string, caption: string): string {
  const size = figureSize(file);
  return `<figure class="handbook-figure"><img src="/assets/screens/${file}"${size} alt="${alt}" loading="lazy" decoding="async"><figcaption>${caption}</figcaption></figure>`;
}

const otherBrowsers = `<h2 id="other-browsers">8. Come from another browser</h2>
      <p>Shaar can bring your tabs, bookmarks and history from Arc, Chrome, Edge and Firefox. Choose <strong>Bookmarks → Bookmarks…</strong>, then <strong>Import…</strong> and your browser. On a new Mac you can also start in the setup. Shaar reads the data of that browser only after you choose it, and changes nothing there.</p>
      <p>The gate shows a round sign for each Space or profile, and its sidebar in the middle. Click a sign to look at another one. <strong>Choose Items</strong> lets you leave out a tab, a folder, the bookmarks, the history or a whole Space. Nothing is copied before you press <strong>Import</strong>.</p>
      ${figure("import-gate.webp", "The import gate with three Spaces from Arc and the sidebar of the Space Garden", "The gate shows what Shaar found. Here are three sample Spaces from Arc.")}

      <h3 id="what-comes-along">What comes along</h3>
      ${legalTable(
        ["From", "What you get in Shaar"],
        [
          [
            "Arc",
            'Spaces with name, icon and color, folders, pinned tabs with the names you gave them, and Favorites. Bookmarks and history come in <a href="/arc-alternative/#bookmarks-and-history">a step of their own</a>.',
          ],
          [
            "Chrome and Edge",
            "Each profile as a Space, with its bookmarks, history, pinned tabs, and open tab groups as folders.",
          ],
          ["Firefox", "The same, and saved tab groups too."],
        ],
      )}
      <p>Open tabs come along if you choose them in <strong>Choose Items</strong>. The first profile goes into the profile you are using. Each other profile of Chrome, Edge or Firefox gets a profile of its own, so accounts stay apart. A tab loads its page when you click it.</p>
      <p>For Safari and Brave, <strong>Import…</strong> asks for a folder or a file and brings bookmarks and history.</p>

      <h3 id="what-stays-behind">What stays behind</h3>
      <ul>
        <li>Passwords, cookies and payment cards. You sign in to your websites once more.</li>
        <li>Extensions. Install them again in Shaar.</li>
        <li>Tab groups that Chrome or Edge saved and closed, and the colors of tab groups.</li>
        <li>The containers of Firefox. Their tabs come along as ordinary tabs.</li>
        <li>Bookmarks that have no room. A profile holds about 5,000, or fewer when their addresses are long. The bookmarks bar comes first, and Shaar tells you how many are missing.</li>
        <li>Visits beyond the newest 100,000 of a profile.</li>
      </ul>
      <p>If the other browser locks its tabs, Shaar says so. Bookmarks and history still come along.</p>

      <h3 id="long-history">A long history</h3>
      <p>The newest pages come first. A very long history can take 20 minutes or more, and you can browse meanwhile. Do not quit Shaar until the import is done. What is missing then does not come by itself.</p>
      <p>Shaar keeps history for one year, imported visits too. To change this, open <strong>Settings → Privacy &amp; Security</strong> and choose three months, one year or no limit under <strong>Keep history for</strong>.</p>

      <h3 id="import-help">If something is in the way</h3>
      <ul>
        <li>macOS 27 keeps other apps out of the data of browsers such as Chrome, Edge and Firefox. Shaar then says so and shows what you can do: choose the folder of the browser, or allow Shaar under <strong>System Settings → Privacy &amp; Security → Files &amp; Folders</strong>. You can also choose a file with bookmarks that you exported there.</li>
        <li>From another Mac, bring the bookmarks file that Chrome, Edge and Firefox export. From Arc, bring the file <code>StorableSidebar.json</code> or the list from <strong>Export Data</strong>.</li>
      </ul>

      <h3 id="undo-import">Undo, or import again</h3>
      <p><strong>Undo Import</strong> on the welcome page takes the Spaces, tabs and bookmarks out again. Bookmarks that you changed since stay, and so does history in a profile you already had.</p>
      <p>If you import again later, Shaar chooses only what is new. To bring a Space once more, click its round sign. You then have a second copy of it.</p>

      <h3 id="export-bookmarks">Take your bookmarks with you</h3>
      <p><strong>Bookmarks → Export Bookmarks…</strong> saves the bookmarks of the profile in one file, in the format that browsers use for bookmarks. You can include your Favorites and pinned tabs.</p>`;

export function handbookPage(): SitePage {
  return {
    path: "/handbook/",
    title: "Handbook: Spaces, profiles and shortcuts",
    heading: "Shaar Handbook",
    description: `Learn how to use Spaces, profiles, split view, keyboard shortcuts, extensions, Mini windows, media, privacy controls, AI agents and imports in Shaar ${release.version}.`,
    body: `<nav class="handbook-toc" aria-label="Handbook sections">
        <p class="handbook-toc-title">On this page</p>
        <ol>
          <li><a href="#spaces-and-profiles">Spaces &amp; profiles</a></li>
          <li><a href="#keyboard-and-nativ">Keyboard shortcuts &amp; ${commandInterfaceName}</a></li>
          <li><a href="#extensions-and-passkeys">Extensions &amp; passkeys</a></li>
          <li><a href="#smart-mini-windows">Smart Mini windows for CLI &amp; OAuth links</a></li>
          <li><a href="#media-meetings-pip">Media, meetings, fullscreen &amp; smart PiP</a></li>
          <li><a href="#privacy-and-devtools">Privacy, site controls &amp; developer tools</a></li>
          <li><a href="#ai-agents">AI agents</a></li>
          <li><a href="#other-browsers">Come from another browser</a></li>
        </ol>
      </nav>

      <h2 id="spaces-and-profiles">1. Spaces &amp; profiles</h2>
      <p>Use a <strong>Space</strong> for each project. Each Space has its own sidebar with tabs, pinned items and folders. Choose a color and a monochrome icon to recognize it at a glance. The icon picker includes faith symbols and the Israeli flag.</p>
      <p>Use separate <strong>profiles</strong> when you need different sign-ins. Each profile has its own cookies, browsing history, download list and extension data. Spaces that share a profile also share its sign-ins for sites like Gmail, Calendar, Drive, Outlook and Teams.</p>
      <p>During profile setup you can connect a Google, Microsoft or Apple account. For Microsoft, you can use a personal account or a work or school account through Entra ID. Choose a download folder for each profile in Settings → Profiles.</p>
      <p>To move a tab or a folder to another Space of the same profile, drag it there in <strong>Library → Spaces</strong>, or choose <strong>Move to Space</strong> in its menu. You can also drag your Spaces into another order there.</p>
      ${figure("spaces.webp", "Three Spaces side by side, each with its own color, icon, folder and tabs", "The Library shows all Spaces side by side, each with its color, icon and tabs.")}
      ${figure("profiles.webp", "Settings showing the profiles Work, Home and Studio, with the theme color and search engine of Work", "Settings → Profiles shows the appearance and search engine of each profile, and how many Spaces use it.")}

      <h3 id="split-view">Split view</h3>
      <p>Choose <strong>Tabs → Split View</strong> or press <code>⌃⇧=</code> to open the tab you used last beside the current one. Use <strong>New Tab to the Right</strong> or <strong>New Tab Below</strong> in a pane's menu to add more panes, and <strong>Separate from Split</strong> to move a tab back to the sidebar. A click inside a pane makes it the active one and works on its page right away; in fullscreen only the selected pane fills the screen.</p>

      <h2 id="keyboard-and-nativ">2. Keyboard shortcuts &amp; ${commandInterfaceName}</h2>
      <p>Press <code>⌘T</code> anywhere to open <strong>${commandInterfaceName}</strong>, Shaar's keyboard-first launcher. Search open tabs, favorites, history, bookmarks, and browser commands from one bar. Use <code>⇧⌘C</code> to copy a clean link stripped of tracking parameters (<code>utm_*</code>, <code>fbclid</code>, <code>gclid</code>, X share codes) while preserving useful parameters like YouTube timestamps, or <code>⌥⇧⌘C</code> to copy structured page context for AI tools.</p>
      <p>All letter shortcuts resolve against your ASCII-capable layout, so <code>⌘C</code>, <code>⌘V</code>, <code>⌘T</code>, <code>⌘L</code>, and <code>⌘W</code> keep working when typing in Hebrew or other non-Latin layouts.</p>
      ${figure("command-t.webp", "Nativ command bar with matching Favorites, open tabs and history over a Shaar browsing Space", "Nativ (⌘T) searches tabs, history, bookmarks, and browser actions without leaving the keyboard.")}
      <div class="legal-table-scroll" tabindex="0"><table class="handbook-shortcuts">
        <thead><tr><th scope="col">Action</th><th scope="col">Shortcut</th></tr></thead>
        <tbody>
          <tr><td>Open ${commandInterfaceName} launcher / new tab</td><td><code>⌘T</code></td></tr>
          <tr><td>Focus address bar</td><td><code>⌘L</code></td></tr>
          <tr><td>Open history</td><td><code>⌘Y</code></td></tr>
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
      </table></div>
      ${figure("hebrew-window.webp", "Shaar in Hebrew, with the sidebar on the right and a Hebrew page beside it", "Full Hebrew and right-to-left support across windows, sidebar, settings, and sheets.")}

      <h3 id="history">History</h3>
      <p>Press <code>⌘Y</code> to open your history as a page. It shows your visits day by day, with a calendar and one bar for each day. Search finds pages from the whole time that is kept. You can show one profile, Space or website only, and delete a page, a day or a whole website.</p>
      ${figure("history.webp", "The history of Shaar with the pages of today and the two days before, a calendar and a bar for each day", "The history page starts with today. A click on a day in the calendar goes there.")}

      <h2 id="extensions-and-passkeys">3. Extensions &amp; passkeys</h2>
      <p><strong>Mac App Store edition:</strong> ${appStore.note} This section describes the download from this website.</p>
      <p>Install extensions directly from the Chrome Web Store through Shaar's native consent sheet. Extension popups dock in a right-hand <strong>side drawer</strong> that stays open when you switch apps — handy when copying a 2FA code from Apple Passwords or an authenticator app.</p>
      <p><strong>Settings → Extensions</strong> lists every extension once and says where it is on. Choose one to see a switch for each profile, its place in the toolbar, its site access and its permissions.</p>
      <p>Each profile keeps its own extensions and extension data. <strong>Use in All Profiles</strong> installs a Chrome Web Store extension in every profile, with one place in the toolbar and one sign-in, so you sign in to a password manager or VPN extension once. You can still turn it off or remove it in a single profile. <strong>Use in Some Profiles</strong> ends the sharing and keeps the sign-in in each profile that has the extension. Extensions are off in private windows.</p>
      <p>The Extensions button in the toolbar shows the extensions of the current profile as icons. Click one to open it. Right-click it, or press Control-Return when it has the keyboard, to pin it, to turn it off in this profile or in all profiles, or to remove it. Pinned extensions that have no room in the toolbar come first.</p>
      <p>Shaar turns off Chromium’s built-in password prompts so they don’t interrupt your <strong>password manager</strong>. ${passkeyNotice}</p>
      ${figure("web-store-bitwarden-consent.webp", "Native Shaar consent sheet when installing Bitwarden from the Chrome Web Store", "Shaar shows requested permissions in a native consent sheet before installing any extension.")}
      ${figure("extensions.webp", "The Extensions panel over a Shaar window, with the icons of four extensions", "The Extensions button at the end of the toolbar shows the extensions of the current profile.")}
      ${figure("extensions-settings.webp", "Settings showing four extensions and, for Bitwarden, a switch for the profile Work", "Settings → Extensions says for each extension in which profiles it is on.")}

      <h2 id="smart-mini-windows">4. Smart Mini windows for CLI &amp; OAuth links</h2>
      <p>When you follow a link from another app or sign in to a CLI tool or MCP server, Shaar can open a <strong>Mini window</strong>. Shaar looks for a matching Space and profile. If it can’t identify a single match, it uses the last active Space.</p>
      <ul>
        <li>Shaar can match <strong>account and workspace hints</strong> to connected accounts. Those hints include OAuth parameters such as <code>login_hint</code>, <code>email</code>, <code>hd</code> (Google Workspace), <code>domain_hint</code> and Microsoft Entra tenant paths.</li>
        <li>If only one Space has the <strong>site</strong> in its favorites or open tabs, Shaar can use that Space. This also works for OAuth <code>redirect_uri</code> and <code>continue</code> targets.</li>
        <li>Choose another Space with the <strong>profile picker</strong> in a Mini window and Shaar remembers your choice for that host.</li>
      </ul>

      <h2 id="media-meetings-pip">5. Media, meetings, fullscreen &amp; smart PiP</h2>
      <p>In <strong>HTML5 fullscreen video</strong>, the sidebar and toolbar disappear so the player fills the screen. The video stays in fullscreen until you leave it.</p>
      <ul>
        <li>Leaving a tab or covering Shaar can open <strong>Picture-in-Picture</strong> for playing videos and active Google Meet or Microsoft Teams calls. The floating window stays visible on another desktop and above an app in fullscreen, and closes when you come back to its page.</li>
        <li>When Shaar remains visible on another monitor, switching apps can leave the video in place.</li>
        <li>Shaar remembers <strong>camera and microphone permissions</strong> for each website and profile, for example for Meet and Teams.</li>
        <li>In a call you can <strong>share a tab, a window or the entire screen</strong>. Only a tab can be shared with its sound.</li>
      </ul>
      ${figure("picture-in-picture.webp", "Floating Picture-in-Picture video window with native Shaar controls", "Automatic Picture-in-Picture keeps videos and active meetings in view when you switch tabs or Spaces.")}
      ${figure("permission-camera-mic-location.webp", "Native Shaar website permission sheet for camera, microphone, and location", "Camera, microphone, location, notifications, and MIDI requests use one consistent native consent sheet.")}

      <h3 id="protected-video">Protected video</h3>
      <p>Some streaming websites open in the <strong>web engine of macOS</strong>, which can play protected video. The page stays in an ordinary tab. We cannot promise that every video plays there.</p>
      <ul>
        <li>Extensions do not work on these pages, and you may need to sign in again. The notice above the page has a button, <strong>Use Chromium for This Site</strong>, that takes the website back to Shaar's usual engine.</li>
        <li>A page in this engine cannot ask before it closes. Save your text there before you close the tab or quit Shaar.</li>
        <li>If protected video does not play on another website, open the site controls and choose <strong>Open This Site in macOS Web Engine</strong>.</li>
        <li>To keep streaming websites in the usual engine, turn off <strong>Open streaming services in the macOS web engine</strong> in Settings → Privacy &amp; Security.</li>
      </ul>

      <h2 id="privacy-and-devtools">6. Privacy, site controls &amp; developer tools</h2>
      <p>Click the site controls button in the address bar to inspect HTTPS status, adjust per-site permissions (camera, microphone, location, pop-ups, auto-PiP), or clear cookies and storage for a single site. When a website asks for a permission, <strong>Not now</strong> lets it ask again later, and <strong>Block</strong> stops it from asking. Shaar also asks before a website connects to an app on your Mac or to devices on your local network. Shaar tries HTTPS first and warns before loading an insecure public page.</p>
      <p>Inactive tabs can sleep automatically to save memory. In Settings → General, choose an inactivity timeout and sites that should stay awake. Shaar keeps pinned and visible tabs awake, along with tabs that have unsaved form input or use audio, camera, microphone, or screen capture. Press <code>F12</code> or <code>⌥⌘I</code> for full Chromium Developer Tools, or use Shaar's built-in Inspector with <strong>Copy for AI</strong> to capture clean element context.</p>
      <p>In a private window, websites can save cookies and data until you close the last private window of the profile. Private windows of the same profile share this data. Files that you download stay on your Mac. To stop websites from saving data there, open <strong>Settings → Privacy &amp; Security</strong> and set <strong>Cookies and site storage</strong> to <strong>Block for every site</strong>. Some websites do not work then.</p>
      ${figure("private-window-light.webp", "Shaar private window on its start page, with the list of its protections", "The start page of a private window says when saved data is erased, and lists the protections.")}
      ${figure("site-controls.webp", "Shaar site controls popover showing permissions and data controls", "Adjust per-site permissions and clear site storage from the address bar.")}
      ${figure("https-first-warning.webp", "HTTPS-first warning before opening an unencrypted public website", "HTTPS-first warns before loading public pages over plain HTTP.")}
      ${figure("sleeping-tabs-settings.webp", "General settings showing inactive-tab timeout and sites that never sleep", "Settings → General controls inactive-tab timeout and sites that stay awake.")}

      <h2 id="ai-agents">7. AI agents</h2>
      <p>An AI agent is a program that does tasks for you, for example a coding assistant. From version 0.3.5, an agent on your Mac can use Shaar: read pages, click, type, open and close tabs, and keep tabs, folders, favorites and Spaces in order. This is off until you turn it on. The Mac App Store edition does not include it.</p>

      <h3 id="connect-an-agent">Connect an agent</h3>
      <ol>
        <li>Open <strong>Settings → AI Agents</strong> and turn on <strong>Let AI agents use Shaar</strong>.</li>
        <li>Under <strong>AI programs</strong>, click <strong>Connect</strong> beside your program. Shaar finds Claude Code, Codex, Antigravity and Cursor. The program can then use Shaar without asking you each time. Cursor may still ask you.</li>
        <li>Start the program again. Then ask for something, for example “Open these three pages in Shaar and compare the prices”.</li>
      </ol>
      <p>For another program that supports MCP, copy <strong>Setup for AI apps (MCP)</strong> on the same page and paste it into the settings of that program. For an agent that works in a terminal, <strong>Install Command</strong> adds the <code>shaar</code> command. <code>shaar help</code> lists everything it can do.</p>

      <h3 id="what-agents-can-do">What an agent can do</h3>
      <ul>
        <li>It can use the tabs of all your regular profiles, with everything you are signed in to. <strong>Private windows</strong> stay closed to it.</li>
        <li>Shaar <strong>does not ask you before a step</strong>, also not before something is sent or bought. You set the rules in the agent.</li>
        <li>While the switch is on, every program that runs under your macOS user account can use Shaar, also one that you did not connect.</li>
        <li>Shaar itself sends nothing to an AI provider. The agent can send what it reads to its maker. The <a href="/privacy/#ai-control">Privacy Policy</a> has the details.</li>
        <li>An agent works in the background and leaves you in the tab where you are, unless you ask it to show you a page.</li>
        <li>An agent can open Shaar when it is closed. Shaar then starts behind the program you work in. If you quit Shaar while an agent works there, no agent opens it for ten minutes.</li>
        <li>In the tab you look at, a pointer with the name of the program shows where it clicks and types. Your own pointer does not move. You can turn this off in <strong>Settings → AI Agents</strong>.</li>
      </ul>

      <h3 id="stop-an-agent">Stop an agent</h3>
      <p>A tab that an agent uses has a sign in the sidebar. To stop it there, choose <strong>Stop AI in this tab</strong> in the menu of the tab. No agent can use the tab then, until you choose <strong>Let AI use this tab again</strong>, close the tab or start Shaar again. To stop everything at once, turn off <strong>Let AI agents use Shaar</strong>.</p>

      ${otherBrowsers}

      <div class="related-links">
        <a href="/download/">Download Shaar ${release.version} ↗</a>
        <a href="/changelog/#current">Read ${release.version} changelog ↗</a>
        <a href="/changelog/#preview">Preview Shaar ${releasePreview.version} ↗</a>
        <a href="/verification/">Security &amp; verification ↗</a>
        <a href="${repository}/issues">Report an issue ↗</a>
      </div>`,
  };
}
