// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { siteOrigin } from "../src/content";
import { sitemapXML } from "../src/sitemap";
import { changedAddresses, indexNowKey, indexNowMessage } from "./indexnow";
import { datedPages, readPageDates, updatedDates } from "./page-dates";

const days: Record<string, string> = { "/": "2026-12-24", "/legal/": "2026-12-19" };
const sitemap = sitemapXML(
  datedPages().filter(({ path }) => path in days),
  (path) => days[path],
);

test("only pages that changed since the last deploy are sent", () => {
  assert.deepEqual(changedAddresses(sitemap, "2026-12-20"), [`${siteOrigin}/`]);
  assert.equal(changedAddresses(sitemap, "2026-12-19").length, 2);
  assert.deepEqual(changedAddresses(sitemap, "2026-12-25"), []);
});

test("the message names the site and where its key is", () => {
  assert.match(indexNowKey, /^[A-Za-z0-9-]{8,128}$/);
  assert.deepEqual(indexNowMessage([`${siteOrigin}/`]), {
    host: "shaar.arcusis.com",
    key: indexNowKey,
    keyLocation: `${siteOrigin}/${indexNowKey}.txt`,
    urlList: [`${siteOrigin}/`],
  });
});

test("every page has the day of its last change", () => {
  const dates = readPageDates();
  assert.deepEqual(
    updatedDates(datedPages(), dates, "today"),
    dates,
    "The text of a page changed. Run pnpm page-dates and commit src/page-dates.json.",
  );
});

test("a changed page gets the new day and the others keep theirs", () => {
  const [home, ...others] = datedPages();
  const before = updatedDates([home, ...others], {}, "2026-12-01");
  const after = updatedDates([{ ...home, title: "New" }, ...others], before, "2026-12-24");
  assert.equal(after["/"].changed, "2026-12-24");
  assert.equal(after["/legal/"].changed, "2026-12-01");
});
