// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { homePage } from "../src/components/home";
import { siteOrigin } from "../src/content";
import { notFoundPage, Pages } from "../src/pages";
import { sitemapXML } from "../src/sitemap";

test("sitemap lists canonical pages with their dates and excludes the not-found page", () => {
  const pages = Pages("", "", "");
  const sitemap = sitemapXML([homePage(), ...pages, notFoundPage], () => "2026-12-24");
  const urls = [...sitemap.matchAll(/<loc>(.*?)<\/loc>/g)].map((match) => match[1]);

  assert.deepEqual(urls, [`${siteOrigin}/`, ...pages.map((page) => `${siteOrigin}${page.path}`)]);
  assert.equal(sitemap.match(/<lastmod>2026-12-24<\/lastmod>/g)?.length, urls.length);
});
