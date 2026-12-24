// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { type SitePage, siteOrigin } from "./content";

export function sitemapXML(pages: SitePage[], changed: (path: string) => string): string {
  const entries = pages
    .filter((page) => page.path !== "/404.html")
    .map(
      ({ path }) => `<url><loc>${siteOrigin}${path}</loc><lastmod>${changed(path)}</lastmod></url>`,
    );
  return `<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">${entries.join("")}</urlset>`;
}
