// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { type SitePage, siteOrigin } from "../content";
import { escapeHtml } from "../html";
import { breadcrumbs, structuredDataScript } from "../structured-data";
import { Footer, Navigation } from "./navigation";

const socialImage = {
  url: `${siteOrigin}/assets/shaar-social.jpg`,
  alt: "Shaar, a free, open-source Mac browser, above a green landscape with a gateway",
};

export function Layout(page: SitePage, content: string): string {
  const title = page.path === "/" ? page.title : `${page.title} · Shaar`;
  const noindex = page.path === "/404.html";
  const canonical = noindex ? "" : `<link rel="canonical" href="${siteOrigin}${page.path}">`;
  const robots = noindex ? '<meta name="robots" content="noindex">' : "";
  const ogUrl = noindex ? "" : `<meta property="og:url" content="${siteOrigin}${page.path}">`;
  return `<!doctype html>
<!-- This Source Code Form is subject to the terms of the Mozilla Public
License, v. 2.0. If a copy of the MPL was not distributed with this
file, You can obtain one at https://mozilla.org/MPL/2.0/. -->
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light"><title>${escapeHtml(title)}</title>
<meta name="description" content="${escapeHtml(page.description)}">${canonical}
${robots}
<meta property="og:type" content="website"><meta property="og:site_name" content="Shaar"><meta property="og:locale" content="en_US"><meta property="og:title" content="${escapeHtml(title)}"><meta property="og:description" content="${escapeHtml(page.description)}">${ogUrl}<meta property="og:image" content="${socialImage.url}"><meta property="og:image:type" content="image/jpeg"><meta property="og:image:width" content="1200"><meta property="og:image:height" content="630"><meta property="og:image:alt" content="${socialImage.alt}">
<meta name="twitter:card" content="summary_large_image"><meta name="twitter:title" content="${escapeHtml(title)}"><meta name="twitter:description" content="${escapeHtml(page.description)}"><meta name="twitter:image" content="${socialImage.url}"><meta name="twitter:image:alt" content="${socialImage.alt}"><link rel="icon" href="/assets/shaar-logo.svg" type="image/svg+xml">
<link rel="preload" href="/assets/fonts/ArcusisSans.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="/assets/styles.css"><script src="/assets/client.js" defer></script>${page.path === "/" ? '<script src="/assets/home.js" defer></script>' : ""}
${structuredDataScript(page)}</head><body id="top">${Navigation(page.path)}<main id="main" tabindex="-1"${page.path !== "/" ? ' class="document-main"' : ""}>${content}</main>${Footer()}</body></html>`;
}

function Breadcrumbs(page: SitePage): string {
  const crumbs = breadcrumbs(page);
  if (!crumbs.length) return "";
  const items = crumbs.map(({ path, name }) => {
    const label = escapeHtml(name);
    return path === page.path
      ? `<li aria-current="page">${label}</li>`
      : `<li><a href="${path}">${label}</a></li>`;
  });
  return `<nav class="breadcrumbs" aria-label="Breadcrumb"><ol>${items.join("")}</ol></nav>`;
}

export function DocumentPage(page: SitePage): string {
  return Layout(
    page,
    `${Breadcrumbs(page)}<header class="document-heading"><h1>${escapeHtml(page.heading)}</h1><p class="document-intro">${escapeHtml(page.description)}</p></header><div class="prose">${page.body}</div>`,
  );
}
