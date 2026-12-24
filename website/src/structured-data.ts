// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { release, repository, type SitePage, siteOrigin } from "./content";

export interface Crumb {
  path: string;
  name: string;
}

const legalPages = new Set(["/privacy/", "/terms/", "/website-terms/", "/copyright/"]);
const organizationId = `${siteOrigin}/#organization`;

/** The way from the home page to a page, as the page shows it above its heading. */
export function breadcrumbs(page: SitePage): Crumb[] {
  if (page.path === "/" || page.path === "/404.html") return [];
  const parent = legalPages.has(page.path) ? [{ path: "/legal/", name: "Legal" }] : [];
  return [{ path: "/", name: "Shaar" }, ...parent, { path: page.path, name: page.heading }];
}

const organization = {
  "@type": "Organization",
  "@id": organizationId,
  name: "Arcusis",
  legalName: "Arcusis LTD",
  url: "https://arcusis.com/",
  logo: `${siteOrigin}/assets/arcusis-logo-green.svg`,
};

const website = {
  "@type": "WebSite",
  "@id": `${siteOrigin}/#website`,
  name: "Shaar",
  url: `${siteOrigin}/`,
  publisher: { "@id": organizationId },
};

function application(page: SitePage): object {
  const download =
    page.path === "/download/"
      ? { downloadUrl: release.dmg.url, fileSize: release.dmg.size }
      : { downloadUrl: `${siteOrigin}/download/` };
  return {
    "@type": "SoftwareApplication",
    "@id": `${siteOrigin}/#app`,
    name: "Shaar",
    description: page.description,
    url: `${siteOrigin}/`,
    applicationCategory: "BrowserApplication",
    operatingSystem: "macOS 26 or later",
    processorRequirements: "Apple silicon",
    softwareVersion: release.version,
    ...download,
    offers: { "@type": "Offer", price: "0", priceCurrency: "USD" },
    license: `${repository}/blob/production/LICENSE`,
    publisher: { "@id": organizationId },
  };
}

function breadcrumbList(crumbs: Crumb[]): object {
  return {
    "@type": "BreadcrumbList",
    itemListElement: crumbs.map(({ path, name }, index) => ({
      "@type": "ListItem",
      position: index + 1,
      name,
      item: `${siteOrigin}${path}`,
    })),
  };
}

/** What a page shows, for search engines. It never says more than the page itself. */
export function structuredData(page: SitePage): object[] {
  const crumbs = breadcrumbs(page);
  const trail = crumbs.length ? [breadcrumbList(crumbs)] : [];
  if (page.path === "/") return [organization, website, application(page)];
  if (page.path === "/download/") return [organization, application(page), ...trail];
  return trail;
}

export function structuredDataScript(page: SitePage): string {
  const graph = structuredData(page);
  if (!graph.length) return "";
  const json = JSON.stringify({ "@context": "https://schema.org", "@graph": graph });
  // "<" would let a text end the script element.
  return `<script type="application/ld+json">${json.replaceAll("<", "\\u003c")}</script>`;
}
