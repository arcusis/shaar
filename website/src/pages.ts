// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { arcPage } from "./arc";
import {
  appcast,
  appStore,
  release,
  releaseNotes,
  releasePreview,
  repository,
  type SitePage,
  streamingNotice,
} from "./content";
import { handbookPage } from "./handbook";
import { escapeHtml } from "./html";
import { copyrightPage, fontCredits } from "./legal/copyright";
import { legalHubPage } from "./legal/hub";
import { privacyPage } from "./legal/privacy";
import { privacyEffective } from "./legal/shared";
import { termsPage } from "./legal/terms";
import { websiteTermsPage } from "./legal/website-terms";
import { commonQuestions, questionList } from "./questions";

const source = `${repository}/blob/production`;
const checksums = [release.dmg, release.zip]
  .map(({ url, sha256 }) => `${sha256}  ${url.split("/").at(-1)}`)
  .join("\n");

function noteGroups(groups: { heading: string; items: string[] }[]): string {
  return groups
    .map(({ heading, items }) => {
      const list = items.map((item) => `<li>${escapeHtml(item)}</li>`).join("");
      return `<h3>${escapeHtml(heading)}</h3><ul>${list}</ul>`;
    })
    .join("");
}

export function Pages(license: string, notice: string, thirdPartyNotices: string): SitePage[] {
  const releaseNotesHtml = noteGroups([
    { heading: `Highlights in ${release.version}`, items: releaseNotes.highlights },
    ...releaseNotes.tour,
  ]);

  return [
    {
      path: "/download/",
      title: "Download for Mac",
      heading: "Download Shaar",
      description:
        "Download Shaar for Macs with Apple silicon and macOS 26 or later. Free and open source, in public beta.",
      body: `<div class="download-panel"><img src="/assets/shaar-icon.png" width="96" height="96" alt="Shaar app icon"><div><h2>Shaar ${release.version}</h2><p>Apple silicon · macOS 26 or later · ${release.dmg.size}</p><a class="button" href="${release.dmg.url}">Download .dmg <span aria-hidden="true">↓</span></a></div></div>
        <aside class="callout"><h2>Public beta</h2><p>${escapeHtml(streamingNotice)}</p><p>Shaar works for daily browsing but still has bugs and missing features. <a href="${repository}/issues">Report problems and ideas</a>.</p></aside>
        <h2>Mac App Store</h2><p class="appstore-soon"><span class="appstore-soon-dot" aria-hidden="true"></span>${appStore.label}</p><p>${escapeHtml(appStore.note)}</p>
        <h2>Install</h2><ol class="install-steps"><li><strong>Open the disk image.</strong> Download the DMG above on an Apple silicon Mac running macOS 26 or later.</li><li><strong>Drag Shaar to Applications.</strong> The published app is Developer ID signed and notarized by Apple.</li><li><strong>Open Shaar from Applications.</strong> Create a profile and a Space, then start browsing.</li></ol>
        <p>Prefer an archive? <a href="${release.zip.url}">Download the ZIP</a> (${release.zip.size}). Intel Macs, Windows and Linux are not currently supported.</p>
        <h2 id="check-the-file">Check the file</h2><p>To make sure that a download is complete and unchanged, compare its SHA-256 sum. In Terminal, run <code>shasum -a 256</code> with the file.</p><pre tabindex="0"><code>${checksums}</code></pre>
        <h2>Updates</h2><p>Release builds use Sparkle for automatic updates. The update feed remains at <a href="${appcast}">${appcast}</a>.</p><p>Before you update from Shaar 0.3.3 or earlier, save your work and close every page with unsaved changes. If Shaar stays open after <strong>Install and Relaunch</strong> and its menus are empty, press Option-Command-Escape, select Shaar and choose <strong>Force Quit</strong>. The update then finishes, and Shaar opens again by itself.</p>
        <h2>Questions</h2>${questionList(commonQuestions)}
        <div class="related-links"><a href="/handbook/">Read the Shaar Handbook ↗</a><a href="/changelog/">Preview Shaar ${releasePreview.version} and read release notes ↗</a><a href="/#spaces">Explore Shaar ${release.version} ↗</a><a href="/arc-alternative/">Coming from Arc ↗</a><a href="/verification/">Security & verification ↗</a><a href="/building/">Build from source ↗</a><a href="${repository}/releases">All published releases ↗</a></div>`,
    },
    handbookPage(),
    arcPage(),
    {
      path: "/changelog/",
      title: "Changelog and release notes",
      heading: "Changelog",
      description: `Preview Shaar ${releasePreview.version} for Mac and read the release notes for the current ${release.version} beta.`,
      body: `<article id="preview" class="release-notes">
        <div class="release-heading"><h2>${releasePreview.version} <span class="tag">Release preview</span></h2></div>
        <p>Here’s what we’re preparing for Shaar ${releasePreview.version}. The <a href="/download/">current download is Shaar ${release.version}</a>.</p>
        ${noteGroups(releasePreview.groups)}
      </article>
      <article id="current" class="release-notes"><div class="release-heading"><h2>${release.version} <span class="tag">Current release</span></h2></div><p>Public beta for macOS 26 or later on Apple silicon. <a href="/handbook/">Read the Shaar Handbook</a> or <a href="/#spaces">see it on the homepage</a>. Feedback belongs in <a href="${repository}/issues">GitHub Issues</a>.</p>${releaseNotesHtml}</article><p class="source-note">The <a href="/privacy/">Privacy Policy</a> changed on ${privacyEffective}. It now describes <a href="/privacy/#ai-control">what else AI programs can do in Shaar</a> after you let them in, <a href="/privacy/#private-windows">what websites can save in a private window</a>, and <a href="/privacy/#on-your-mac">how long history is kept</a>.</p><p class="source-note"><a href="/download/">Download Shaar ${release.version}</a>. <a href="${release.url}">Release ${release.version} notes and assets</a>.</p>`,
    },
    {
      path: "/building/",
      title: "Build the browser from source",
      heading: "Build Shaar from source",
      description:
        "Clone the repository, build the app with its Chromium engine, and run the checks.",
      body: `<h2>Requirements</h2><ul><li>Apple silicon Mac with macOS 26 or later.</li><li>Xcode 26 or later and Swift 6.2 or newer.</li><li>Git, curl and jq.</li><li>Python 3.13, available as <code>python3.13</code>. The Python 3.9 in Apple's developer tools is too old. To use a newer version, set <code>BOOTSTRAP_PYTHON</code> to its path.</li><li>For this website only: Node.js 22.16 or later and pnpm.</li></ul>
        <h2>Get the source</h2><pre tabindex="0"><code>git clone https://github.com/arcusis/shaar.git
cd shaar</code></pre>
        <h2>Set up the checkout</h2><pre tabindex="0"><code>bash scripts/bootstrap.sh</code></pre><p>Run this once per clone. It creates <code>.venv</code> with the pinned Python packages and downloads the pinned check tools into <code>build/ci-tools</code>. The bundle script stops without it.</p>
        <h2>Build the browser with its engine</h2><pre tabindex="0"><code>bash scripts/bundle-app.sh --with-engine</code></pre><p>The result is <code>build/Shaar.app</code>, signed ad hoc for local development. The script downloads the pinned Chromium framework, checks its SHA-256 and verifies the extracted payload. This is a development build, not a notarized release.</p>
        <h2>Build the interface without the engine</h2><pre tabindex="0"><code>swift build
swift run ArcusisBrowser</code></pre><p>This builds the UI-only preview without downloading Chromium. It does not render webpages. Development builds have no live update feed.</p>
        <h2>Run checks</h2><pre tabindex="0"><code>swift test --jobs 2
swift format lint --strict --recursive Package.swift Sources Tests
.venv/bin/python scripts/check-license-headers.py</code></pre><p>Engine probes and Python tooling have additional setup. See the <a href="${source}/CONTRIBUTING.md">contributor guide</a> and <a href="${source}/Notebook/Architecture/Build_And_Run.md">full build instructions</a>.</p>
        <h2>Build this website</h2><pre tabindex="0"><code>cd website
pnpm install --frozen-lockfile
pnpm check
pnpm wrangler dev</code></pre><p>Local development needs no Cloudflare token. See <a href="${source}/website/README.md">website setup</a> for hosting and release-content maintenance.</p>`,
    },
    privacyPage(),
    legalHubPage(),
    termsPage(),
    websiteTermsPage(),
    copyrightPage(),
    {
      path: "/verification/",
      title: "Security and download checks",
      heading: "Security and verification",
      description: "Release checks, security reporting and the limits of our verification.",
      body: `<h2>Report a vulnerability</h2><p>Use <a href="${repository}/security/advisories/new">GitHub Security Advisories</a>. Include the affected version or commit, impact and safe reproduction steps. Do not publish unpatched vulnerabilities or include secrets and unrelated personal information.</p><aside class="callout"><h2>Support window</h2><p>Shaar has no fixed support window or promised security update service. The bundled Chromium engine is pinned; a pin does not provide ongoing security updates. Read the <a href="${source}/SECURITY.md">security policy</a>.</p></aside>
        <h2>Check a downloaded app</h2><p>After copying the published release to Applications, these read-only commands inspect its signature and Gatekeeper assessment:</p><pre tabindex="0"><code>codesign --verify --deep --strict --verbose=2 /Applications/Shaar.app
codesign -dv --verbose=4 /Applications/Shaar.app
spctl --assess --type execute --verbose=4 /Applications/Shaar.app</code></pre><p>Expected release identity: bundle identifier <code>com.arcusis.browser</code>, Developer ID Application for Arcusis LTD, team <code>F9Z784RA6D</code>. A successful local check applies to that installed artifact; it does not audit every browser feature or upstream engine source.</p>
        <h2>What release tooling verifies</h2><p>Release tooling signs nested components, verifies signatures, notarizes and staples the app and DMG, and signs the Sparkle update archive. The release workflow cross-checks public download metadata, bundle identity, versions, feed URL and Ed25519 signature before publishing the appcast. See <a href="${source}/Notebook/Release_And_CI/Releasing.md">release verification</a>.</p>
        <h2>What development checks establish</h2><p>Source tests, engine probes and hosted UI captures provide different evidence. A green source check does not prove physical-device behavior, real account sign-in, every extension, permission prompt or website compatibility. A matching engine archive hash proves payload integrity against the pin, not upstream source provenance or signer identity.</p><p>Read <a href="${source}/Notebook/Verification/Source_And_Native_Verification.md">source and native verification</a>, <a href="${source}/Notebook/Verification/Test_Coverage.md">test coverage</a> and the <a href="${repository}/actions">workflow results</a>.</p>`,
    },
    {
      path: "/license/",
      title: "License & credits",
      heading: "License and credits",
      description:
        "Shaar is licensed under the Mozilla Public License 2.0. Dependencies retain their own licenses.",
      body: `<h2>Shaar</h2><p>Copyright © 2026 Arcusis LTD. Source available at <a href="${repository}">arcusis/shaar</a>.</p><h2>Credits</h2><p>Shaar's browser design is inspired by Arc, made by The Browser Company. Shaar is independent and is not affiliated with, sponsored by or endorsed by The Browser Company.</p><p>Built on <a href="https://www.chromium.org/">Chromium</a> through the Shaar engine, with <a href="https://sparkle-project.org/">Sparkle</a> for updates and <a href="https://publicsuffix.org/">Public Suffix List</a> data. See <a href="${source}/CREDITS.md">full project credits</a> and <a href="/notice/">third-party notices</a>. The <a href="/copyright/">copyright and notices</a> page lists the main components and trademarks.</p><p>${fontCredits}</p><h2 id="mpl">Mozilla Public License 2.0</h2><p>The repository license follows verbatim. <a href="/licenses/MPL-2.0.txt">Download the license text</a>.</p><pre class="license-text" tabindex="0">${escapeHtml(license)}</pre>`,
    },
    {
      path: "/notice/",
      title: "Third-party notices",
      heading: "Third-party notices",
      description: "Repository notices and third-party license references, preserved in public.",
      body: `<h2>NOTICE</h2><pre class="license-text" tabindex="0">${escapeHtml(notice)}</pre><h2>Additional third-party notices</h2><pre class="license-text" tabindex="0">${escapeHtml(thirdPartyNotices)}</pre><p>Read all bundled licenses offline in <strong>Shaar → About Shaar → Acknowledgements</strong>. <a href="/license/">Shaar license & credits</a>.</p>`,
    },
  ];
}

export const notFoundPage: SitePage = {
  path: "/404.html",
  title: "Page not found",
  heading: "Page not found",
  description: "This address has no page on the Shaar site.",
  body: '<p><a class="button" href="/">Back to Shaar <span aria-hidden="true">↗</span></a></p>',
};
