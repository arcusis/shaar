// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { arcusisUrl, release, repository } from "../content";
import { escapeHtml } from "../html";

const primaryLinks = [
  ["/#spaces", "Features"],
  ["/handbook/", "Handbook"],
  ["/changelog/", "Changelog"],
  ["/building/", "Build"],
  [repository, "GitHub"],
] as const;

function navigationLink(href: string, label: string, currentPath: string): string {
  return `<a href="${href}"${href === currentPath ? ' aria-current="page"' : ""}>${escapeHtml(label)}</a>`;
}

function links(currentPath: string): string {
  return primaryLinks.map(([href, label]) => navigationLink(href, label, currentPath)).join("");
}

export function Wordmark(): string {
  return `<a class="wordmark" href="/" aria-label="Shaar home"><img src="/assets/shaar-logo.svg" width="36" height="36" alt="">Shaar</a>`;
}

function downloadButton(): string {
  return `<a class="button button-small" href="/download/">Download</a>`;
}

// Nav that sits inside the home hero frame.
export function HeroNavigation(): string {
  return `<div class="hero-nav-bar"><nav class="hero-nav wrap" aria-label="Main navigation">${Wordmark()}<div class="hero-nav-links">${links("/")}</div><div class="nav-actions">${downloadButton()}<button class="menu-control" type="button" aria-expanded="false" aria-controls="hero-mobile-navigation" hidden>Menu</button></div></nav><nav class="mobile-nav hero-mobile-nav" id="hero-mobile-navigation" aria-label="Hero mobile navigation">${links("/")}${navigationLink("/privacy/", "Privacy", "/")}</nav></div>`;
}

// Sticky bar. On the home page it slides in once the hero frame scrolls away.
export function Navigation(currentPath: string): string {
  const home = currentPath === "/";
  return `<a class="skip-link" href="${home ? "#hero-title" : "#main"}">Skip to content</a>
    <header class="site-header"${home ? " data-home" : ""}>
      <div class="site-header-inner wrap">${Wordmark()}
        <nav class="desktop-nav" aria-label="${home ? "Sticky navigation" : "Main navigation"}">${links(currentPath)}</nav>
        <div class="nav-actions">${downloadButton()}<button class="menu-control" type="button" aria-expanded="false" aria-controls="mobile-navigation" hidden>Menu</button></div>
      </div>
      <nav class="mobile-nav" id="mobile-navigation" aria-label="Mobile navigation">${links(currentPath)}${navigationLink("/privacy/", "Privacy", currentPath)}</nav>
    </header>`;
}

function ParentCompany(): string {
  return `<a class="footer-parent" href="${arcusisUrl}"><img src="/assets/arcusis-logo-green.svg" width="114" height="30" alt="Arcusis" loading="lazy"> <span>The company behind Shaar</span></a>`;
}

export function Footer(): string {
  const groups = [
    [
      "Get",
      [
        ["/download/", "Download for Mac"],
        ["/changelog/", "Changelog"],
        ["/building/", "Build from source"],
      ],
    ],
    [
      "Learn",
      [
        ["/handbook/", "Handbook"],
        ["/arc-alternative/", "Coming from Arc"],
        ["/verification/", "Security"],
      ],
    ],
    [
      "Legal",
      [
        ["/legal/", "Legal"],
        ["/privacy/", "Privacy"],
        ["/terms/", "License agreement"],
        ["/website-terms/", "Website terms"],
        ["/copyright/", "Copyright & notices"],
      ],
    ],
    [
      "Source",
      [
        [repository, "GitHub"],
        [`${repository}/issues`, "Issues"],
        [`${repository}/blob/production/CONTRIBUTING.md`, "Contribute"],
      ],
    ],
  ] as const;
  return `<footer class="site-footer"><div class="footer-grid wrap">
      <div class="footer-brand">${Wordmark()}<p>A native Mac browser built on Chromium.</p></div>
      ${groups.map(([title, items]) => `<div class="footer-group"><h2>${title}</h2>${items.map(([href, label]) => `<a href="${href}">${label}</a>`).join("")}</div>`).join("")}
    </div>
    <div class="footer-bottom wrap">${ParentCompany()}<small>© 2026 Arcusis LTD. All rights reserved.</small><span class="mono">Shaar ${release.version} · MPL-2.0</span><a class="mono" href="#top">Back to top ↑</a></div></footer>`;
}
