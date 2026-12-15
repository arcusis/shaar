// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { appcast, repository, type SitePage } from "../content";
import {
  company,
  contactAdvisory,
  legalEmail,
  legalTable,
  relatedLinks,
  sourceBlob,
  updatedLine,
} from "./shared";

const editionTable = legalTable(
  ["", "Website download", "Mac App Store"],
  [
    [
      "Updates",
      "Sparkle checks the update feed and downloads from GitHub Releases",
      "The App Store",
    ],
    [
      "Contacts GitHub or Sparkle",
      "Yes, for update checks and downloads",
      "No. The edition does not include Sparkle",
    ],
    [
      "Data location",
      "<code>~/Library/Application Support/Arcusis Browser</code> and <code>~/Library/Caches/Shaar</code>",
      "The app's sandbox container under <code>~/Library/Containers/</code>",
    ],
    ["Chromium crash handler", "Included in the engine", "Removed from the package"],
    [
      "Sandbox",
      "Hardened runtime, Developer ID signed and notarized",
      "App Sandbox with the entitlements listed under Permissions",
    ],
  ],
);

const requestsTable = legalTable(
  ["When", "Request", "Who receives it"],
  [
    [
      "Update check (website download only)",
      `Fetches the <a href="${appcast}">update feed</a>; downloads a new version from GitHub Releases when you accept it`,
      "GitHub, which sees your IP address and standard request data. Shaar does not turn on Sparkle's anonymous system profile",
    ],
    [
      "You connect a Google, Microsoft or Apple account to a profile",
      "Opens the provider's own sign-in page inside that profile. For Google it also reads the signed-in account list from the page in your profile. Shaar then loads the account photo address the provider returned, with no cookies or credentials, only over HTTPS and following redirects only on the same host",
      "The provider, under its own privacy policy. The name, email address and photo are stored only on your Mac, in that profile's preferences",
    ],
    [
      "You search from the address bar or Nativ",
      "Opens the results page of the search engine you chose (Google by default; DuckDuckGo, Brave Search, Kagi, Startpage, Ecosia, Bing and Perplexity are the alternatives) with your query",
      "That search engine. Shaar does not request remote search suggestions and does not send what you type to Arcusis",
    ],
    [
      "You browse",
      "The engine requests the pages, images, scripts and other resources of the sites you visit, and it resolves their names through your system's DNS settings",
      "The sites you visit and their service providers",
    ],
    [
      "You install or update an extension from the Chrome Web Store",
      "Opens the Chrome Web Store page, downloads the extension, and later checks for extension updates",
      "Google, as operator of the Chrome Web Store and its update service. Only used if you install an extension",
    ],
    [
      "Security components",
      "The engine's component updater is limited to a fixed list of security components and a fixed set of update and download hosts, sends no cookies, and drops optional request fields",
      "The hosts on that list, which are operated by Google",
    ],
    [
      "You use developer tools on a page",
      "Inspector source features can fetch source maps from the same site as the page you are inspecting, with short timeouts, and Shaar rejects redirects to another site. An optional agent bridge listens only on the loopback address (<code>127.0.0.1</code> or <code>::1</code>)",
      "The page's own server, or only software on your own Mac",
    ],
  ],
);

const permissionsTable = legalTable(
  ["Permission", "Why", "Control"],
  [
    [
      "Camera and microphone",
      "Video calls and recording on sites you allow",
      "Per-site prompt. macOS also asks. Private windows never save the choice",
    ],
    ["Location", "Maps and delivery sites you allow", "Per-site prompt. macOS also asks"],
    [
      "USB, serial, HID and Bluetooth devices",
      "A site you allow can ask to connect to a device you pick in Shaar's chooser, including security keys and phones used for passkey sign-in. Data from the device goes to that site, not to Arcusis",
      "Per-site prompt and Shaar's device chooser. Bluetooth also needs a macOS permission. Mac App Store edition: the sandbox lists no USB or Bluetooth access, so these devices may be unavailable or limited there",
    ],
    [
      "Screen sharing",
      "Sharing a window, screen or tab on a site you allow",
      "Shaar's picker and a macOS permission",
    ],
    [
      "Downloads folder and files you choose",
      "Saving downloads and uploading files you pick",
      "Mac App Store edition: sandbox access to the Downloads folder and to files you choose in a file dialog",
    ],
    [
      "Network (outgoing)",
      "Loading websites",
      "Mac App Store edition: the sandbox grants outgoing connections only",
    ],
  ],
);

function body(): string {
  return `<aside class="callout"><h2>In short</h2><p>${company} does not collect your personal data through Shaar. Shaar has no accounts, no advertising, no analytics and no telemetry, and it does not send your browsing history, tabs, bookmarks or passwords to ${company}. Your browsing data stays on your Mac. This matches the "Data Not Collected" privacy label of the Mac App Store edition.</p></aside>
    ${updatedLine()}
    <p>This policy covers the Shaar app for macOS in both editions, the website download and the Mac App Store edition, and this website. ${company} ("Arcusis", "we") issues it. Where we say Arcusis does not "collect" data, we mean that the data never leaves your Mac for Arcusis or for a third party working for Arcusis.</p>

    <h2 id="editions">Two editions</h2>
    <p>The two editions share the same browser. They differ in how they update and where they keep data.</p>
    ${editionTable}

    <h2 id="stored-on-your-mac">Data stored on your Mac</h2>
    <p>Shaar keeps what a browser needs on your own disk:</p>
    <ul>
      <li><strong>Your workspace:</strong> windows, Spaces, tabs, pinned tabs, folders, theme colors and Favorites, in <code>workspace.json</code> with a backup copy, rolling session backups from the last 24 hours (used to restore tabs after an unexpected quit) and the most recently closed window.</li>
      <li><strong>Profile data:</strong> each profile keeps its own cookies, site storage, history, bookmarks, downloads list, site permissions, extensions and extension data. Spaces that share a profile share this data. Different profiles never do.</li>
      <li><strong>Site icons:</strong> a small cache of favicons for saved tabs and Favorites, kept per profile, at most 512 icons.</li>
      <li><strong>Connected accounts:</strong> the email address, name and photo of an account you connect, in that profile's preferences. Shaar does not copy credentials, tokens or cookies into preferences.</li>
      <li><strong>Encryption key:</strong> a "Shaar Safe Storage" item in your macOS Keychain protects the cookies the engine stores.</li>
      <li><strong>Inspector screenshots:</strong> a temporary cache in your Caches folder.</li>
      <li><strong>Bug reports:</strong> when you create one from the page tools, Shaar builds a file on your Mac with a screenshot, recent console messages and a page-level network log. Nothing is uploaded. It may still contain sensitive data, so check it before you share it.</li>
    </ul>
    <p>Private windows keep their tabs out of the saved workspace, use temporary storage and do not save history. The engine erases that storage after the last private window of a profile closes.</p>

    <h2 id="network-requests">Network requests</h2>
    <p>Shaar is a browser, so most of its network traffic goes to websites you choose to visit. Besides that, these are the requests Shaar and its engine make, and who receives them.</p>
    ${requestsTable}
    <p>Shaar contains no analytics or advertising software and no crash-reporting or telemetry service operated by ${company}. The engine is Chromium with changes that remove or disable Google-service integrations; Shaar does not include Google sign-in to the browser, Chrome sync or Google Safe Browsing.</p>

    <h2 id="crash-reports">Crash and diagnostic data</h2>
    <p>${company} does not receive crash reports from Shaar. If macOS creates a crash log, it stays on your Mac unless you choose to share it with Apple or app developers in macOS System Settings, which is Apple's setting and is governed by Apple's privacy policy. The Mac App Store edition does not include Chromium's crash handler. If you report a problem on GitHub, you decide what to attach.</p>

    <h2 id="permissions">Permissions</h2>
    <p>Camera, microphone, location and similar requests come from websites. Shaar asks you first, tied to the site, the page and the profile, and macOS asks as well. Data from a device you allow goes to that website, not to ${company}. Unsupported permission types are denied. You can review and reset them in the site controls.</p>
    ${permissionsTable}

    <h2 id="handoff">Handoff</h2>
    <p>Shaar offers the address and title of the page in the active window to Apple's Handoff, so you can continue it on your other Apple devices that are signed in to the same Apple Account. That traffic is between your devices and Apple. You can turn it off in macOS System Settings under General, AirDrop &amp; Handoff.</p>

    <h2 id="websites-and-extensions">Websites, extensions and other services</h2>
    <p>What a website or an extension does with your data is up to it and its privacy policy. An extension can read the pages you let it access, so review its permissions before you install it. If you ask Shaar to copy page details for an AI tool, Shaar puts them on your clipboard and sends them nowhere; what you paste them into is your choice. Pasting the one-time agent bridge command into a coding tool gives that tool control of one tab on your Mac: it can read the page, its network responses and screenshots, run scripts in the page with your signed-in session, and reload the page or navigate within the same site. The connection is limited to your own Mac, is not available in private windows, and ends when you revoke it or after ten minutes.</p>
    <p>Our website and the download links lead to GitHub, which handles those requests under <a href="https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement">its privacy statement</a>. The Mac App Store is operated by Apple under <a href="https://www.apple.com/legal/privacy/">Apple's privacy policy</a>. Apple may give us aggregate download and crash statistics for the App Store edition; they do not identify you.</p>

    <h2 id="this-website">This website</h2>
    <p>This site uses no third-party trackers, analytics scripts, embedded videos, advertising or external font requests, and sets no cookies. Pages, fonts, styles and scripts are served from this site. Our content security policy blocks connections to other origins.</p>
    <p>Your browser contacts Cloudflare to load the site. Cloudflare processes connection information, including IP addresses, to serve and protect it; see <a href="https://www.cloudflare.com/privacypolicy/">Cloudflare's privacy policy</a>. We rely on our legitimate interest in delivering and securing the site.</p>

    <h2 id="retention-and-deletion">Keeping and deleting your data</h2>
    <p>${company} holds no Shaar user data, so there is nothing for us to erase. You control what is on your Mac. Delete a profile or clear a site's data from Shaar's settings and site controls. To remove everything, quit Shaar and delete its data folder (the website download) or its container folder (the Mac App Store edition), then remove the "Shaar Safe Storage" item in Keychain Access if you want. You can revoke any site permission at any time.</p>

    <h2 id="your-rights">Your rights</h2>
    <p>Under data protection laws such as the EU and UK GDPR and Israel's Protection of Privacy Law, 5741-1981, you may ask what personal data an organization holds about you and ask for access, correction or deletion, and you may object to processing. For Shaar, ${company} holds no such data beyond what a web request to this website or to GitHub inevitably involves, but you can still ask. You may also complain to your data protection authority, for example the Privacy Protection Authority in Israel or your local EU supervisory authority.</p>
    <p>Shaar is a general-purpose browser. It is not designed for children, and it has no feature that identifies a user's age.</p>

    <h2 id="changes">Changes</h2>
    <p>If Shaar begins to collect data, we will update this policy and the App Store privacy label first, and ask for your consent where the law or the App Store requires it. The date at the top shows the latest version. The <a href="${sourceBlob}/website/src/legal/privacy.ts">page source</a> and the app source are public, so every change can be checked.</p>

    <h2 id="contact">Contact</h2>
    <p>${company} is the data controller for this website and the publisher of Shaar. For privacy questions or requests, including access, correction or deletion requests under the GDPR or Israeli privacy law, email <a href="mailto:${legalEmail}">${legalEmail}</a>. Security vulnerabilities go through a <a href="${contactAdvisory}">private GitHub security advisory</a>.</p>
    ${relatedLinks([
      ["/legal/", "Legal hub"],
      ["/terms/", "Terms and EULA"],
      ["/verification/", "Security and verification"],
      [repository, "Source code"],
    ])}`;
}

export function privacyPage(): SitePage {
  return {
    path: "/privacy/",
    title: "Privacy Policy",
    heading: "Privacy policy",
    description:
      "Shaar does not collect personal data. What stays on your Mac, which network requests the app makes, and what differs between the website download and the Mac App Store edition.",
    body: body(),
  };
}
