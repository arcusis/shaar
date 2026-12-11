// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { commandInterfaceName, release, repository, type SitePage } from "../content";
import { ShaarDemo } from "./demo";
import { Landscape, SkyControl } from "./landscape";
import { Layout } from "./layout";
import { HeroNavigation } from "./navigation";
import { FeatureTour } from "./tour";

function DownloadButton(variant: "dark" | "light" = "dark"): string {
  const cls = variant === "light" ? "split-button split-button--light" : "split-button";
  return `<a class="${cls}" href="/download/"><span class="split-main"><span aria-hidden="true">↓</span> Download for Mac</span><span class="split-meta">Apple silicon</span></a>`;
}

function Hero(): string {
  return `<section class="hero-frame" aria-labelledby="hero-title">${Landscape()}${HeroNavigation()}
    <div class="hero-copy">
      <h1 id="hero-title">Your gateway<br>to the web</h1>
      <p class="hero-lede">A native Mac browser powered by Chromium. Separate work, personal life, and projects into Spaces with isolated profiles.</p>
      <div class="hero-actions">${DownloadButton()}<a class="hero-secondary-link" href="/handbook/">Read the Handbook →</a></div>
      <p class="hero-meta mono">macOS 26 or later · Free and open source · v${release.version} beta available</p>
    </div>
    <div class="hero-bottom"><p>Shaar (<span lang="he" dir="rtl">שער</span>) means gateway in Hebrew</p>${SkyControl()}</div>
  </section>
  <div class="hero-window">${ShaarDemo()}</div>
  <div class="beta-bar"><p>Public beta — expect rough edges, and report issues on GitHub.</p><div class="beta-links"><a href="/changelog/">What's in ${release.version}</a><a href="/handbook/">Handbook</a><a href="${repository}">GitHub ↗</a></div></div>`;
}

function Closing(): string {
  return `<section class="closing-band" aria-labelledby="closing-title">
    <div class="closing-inner">
      <div class="closing-grid">
        <div class="closing-copy">
          <div class="closing-lead">
            <img src="/assets/shaar-icon.png" width="56" height="56" alt="" loading="lazy" decoding="async">
            <p class="mono closing-kicker">OPEN SOURCE · MPL-2.0 · APPLE SILICON</p>
          </div>
          <h2 id="closing-title">Built in the open.<br>Ready for your Mac.</h2>
          <p class="closing-desc">Shaar is developed in public by Arcusis. Download the signed beta, inspect the source on GitHub, or build it locally with Xcode 26.</p>
          <div class="closing-actions">
            ${DownloadButton("light")}
            <p class="closing-meta mono">Current release ${release.version} · macOS 26 or later · <a href="/changelog/">Release notes</a></p>
          </div>
          <p class="closing-links"><a class="dark-link" href="${repository}">Source on GitHub ↗</a><a class="dark-link" href="/verification/">Verify signature</a><a class="dark-link" href="/privacy/">Privacy details</a><a class="dark-link" href="/building/">Build from source</a></p>
        </div>
        <dl class="trust-grid">
          <div class="trust-cell"><dt class="mono">License</dt><dd><strong>MPL-2.0</strong><span>Full repository public on GitHub, buildable with Xcode 26 and Swift 6.2.</span></dd></div>
          <div class="trust-cell"><dt class="mono">Release signing</dt><dd><strong>Apple Notarized</strong><span>Developer ID signed and stapled; inspect locally with <code>codesign</code> and <code>spctl</code>.</span></dd></div>
          <div class="trust-cell"><dt class="mono">Updates</dt><dd><strong>Sparkle Ed25519</strong><span>Signed release archives verified against the public GitHub Pages appcast.</span></dd></div>
          <div class="trust-cell"><dt class="mono">This website</dt><dd><strong>Zero tracking</strong><span>No analytics, third-party scripts, cookies, or external font requests.</span></dd></div>
        </dl>
      </div>
    </div>
  </section>`;
}

export function HomePage(fontFiles?: string[]): string {
  const page: SitePage = {
    path: "/",
    title: "Shaar · Your gateway to the web",
    description: `Shaar is a Mac browser built on Chromium with Spaces, separate profiles and ${commandInterfaceName} search. Free and open source, in public beta.`,
    heading: "",
    body: "",
  };
  return Layout(page, `${Hero()}${FeatureTour()}${Closing()}`, fontFiles);
}
