// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { appStore, release, releasePreview, repository, type SitePage } from "../content";
import { ShaarDemo } from "./demo";
import { Landscape, SkyControl } from "./landscape";
import { Layout } from "./layout";
import { HeroNavigation } from "./navigation";
import { FeatureTour } from "./tour";

function DownloadButton(): string {
  return `<a class="button download-button" href="/download/">
    <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3v12m-5-5 5 5 5-5M4 15v4a1 1 0 0 0 1 1h14a1 1 0 0 0 1-1v-4"/></svg>
    Download for Mac
  </a>`;
}

function Hero(): string {
  return `<section class="hero-frame" aria-labelledby="hero-title">
    ${Landscape()}
    ${HeroNavigation()}
    <div class="hero-copy wrap">
      <h1 id="hero-title" tabindex="-1">Your gateway<br>to the web.</h1>
      <p class="hero-lede">Shaar is a free, open-source Mac browser built on Chromium. Group tabs in Spaces and keep accounts separate with profiles.</p>
      <div class="hero-actions">
        ${DownloadButton()}
        <a class="hero-secondary-link" href="#preview">View demo<span aria-hidden="true">↓</span></a>
      </div>
      <p class="hero-meta">Apple silicon · macOS 26 or later <span>·</span> <a href="/changelog/#preview">Preview Shaar ${releasePreview.version}</a></p>
      <p class="appstore-soon"><span class="appstore-soon-dot" aria-hidden="true"></span>${appStore.label}</p>
    </div>
    <div class="hero-bottom">
      <div class="wrap"><p>Shaar (<span lang="he" dir="rtl">שער</span>) means “gateway” in Hebrew.</p>${SkyControl()}</div>
    </div>
  </section>`;
}

function Preview(): string {
  return `<section class="preview wrap" id="preview" aria-labelledby="preview-title">
    <div class="preview-copy">
      <h2 id="preview-title">Switch Spaces.</h2>
      <p><span class="preview-instruction">Choose a Space below the tabs. </span>Work and Freight share sign-ins through one profile. Hasbara uses a separate profile.</p>
      <a class="text-link" href="/handbook/#spaces-and-profiles">Spaces in the Handbook<span aria-hidden="true">→</span></a>
    </div>
    ${ShaarDemo()}
  </section>`;
}

function Closing(): string {
  return `<section class="closing-band" aria-labelledby="closing-title">
    <div class="closing-inner wrap">
      <div class="closing-copy">
        <img src="/assets/shaar-icon.png" width="88" height="88" alt="" loading="lazy" decoding="async">
        <h2 id="closing-title">Get Shaar for Mac.</h2>
        <p>Shaar is in public beta. Expect rough edges and <a href="${repository}/issues">report issues on GitHub</a>.</p>
        ${DownloadButton()}
        <p class="closing-meta">Current release <a href="/changelog/#current">${release.version}</a> · Apple silicon · macOS 26 or later</p>
      </div>
      <dl class="trust">
        <div><dt>Source</dt><dd>Licensed under MPL-2.0. <a href="${repository}">View on GitHub</a> or <a href="/building/">build with Xcode 26 or later</a>.</dd></div>
        <div><dt>Signing</dt><dd>Signed with Developer ID and notarized by Apple. <a href="/verification/">Verify your download</a>.</dd></div>
        <div><dt>Updates</dt><dd>Sparkle checks for updates and verifies signed release archives.</dd></div>
        <div><dt>Website</dt><dd>No third-party trackers, analytics scripts or external font requests. <a href="/privacy/">Read about privacy</a>.</dd></div>
      </dl>
    </div>
  </section>`;
}

export function homePage(): SitePage {
  return {
    path: "/",
    title: "Shaar: free, open-source Mac browser with Spaces",
    description:
      "Shaar is a free, open-source browser for Mac, built on Chromium. It has Spaces, separate profiles, a sidebar for your tabs and split view. Public beta.",
    heading: "Your gateway to the web.",
    body: `${Hero()}${Preview()}${FeatureTour()}${Closing()}`,
  };
}

export function HomePage(): string {
  const page = homePage();
  return Layout(page, page.body);
}
