// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { Footer } from "../src/components/navigation";
import { appcast } from "../src/content";
import { Pages } from "../src/pages";
import { sitemapXML } from "../src/sitemap";

const pages = Pages("License", "Notice", "Third-party notices");
const byPath = (path: string) => pages.find((page) => page.path === path);

test("legal hub, privacy, terms and copyright pages exist and keep /privacy/", () => {
  for (const path of ["/legal/", "/privacy/", "/terms/", "/copyright/"]) {
    assert.ok(byPath(path), path);
  }
  const sitemap = sitemapXML(pages);
  for (const path of ["/legal/", "/privacy/", "/terms/", "/copyright/"]) {
    assert.ok(sitemap.includes(`${path}</loc>`), path);
  }
});

test("hub links every legal document", () => {
  const document = parseHTML(`<main>${byPath("/legal/")?.body}</main>`).document;
  const hrefs = [...document.querySelectorAll("a")].map((link) => link.getAttribute("href"));
  for (const path of ["/privacy/", "/terms/", "/copyright/"]) assert.ok(hrefs.includes(path), path);
});

test("footer links the legal hub and each document", () => {
  const document = parseHTML(Footer()).document;
  const hrefs = [...document.querySelectorAll("footer a")].map((link) => link.getAttribute("href"));
  for (const path of ["/legal/", "/privacy/", "/terms/", "/copyright/"]) {
    assert.ok(hrefs.includes(path), path);
  }
});

test("privacy policy names both editions and the update feed only for the website download", () => {
  const body = byPath("/privacy/")?.body ?? "";
  assert.match(body, /Mac App Store/);
  assert.match(body, /Website download/);
  assert.ok(body.includes(appcast));
  assert.match(body, /Data Not Collected/);
});

test("terms point the Mac App Store edition to Apple's Standard EULA", () => {
  const body = byPath("/terms/")?.body ?? "";
  assert.ok(body.includes("https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"));
  assert.match(body, /Mozilla Public License 2\.0/);
});

test("copyright page credits Arcusis LTD, MPL-2.0, Chromium and the tracker list", () => {
  const body = byPath("/copyright/")?.body ?? "";
  for (const text of ["Arcusis LTD", "MPL-2.0", "Chromium", "CC BY-SA 3.0", "chrome://credits"]) {
    assert.ok(body.includes(text), text);
  }
});

test("legal pages link only to internal pages that exist", () => {
  const known = new Set(pages.map((page) => page.path));
  for (const path of ["/legal/", "/privacy/", "/terms/", "/copyright/"]) {
    const document = parseHTML(`<main>${byPath(path)?.body}</main>`).document;
    for (const link of document.querySelectorAll("a")) {
      const href = link.getAttribute("href") ?? "";
      if (!href.startsWith("/") || href.startsWith("/licenses/")) continue;
      const target = href.split("#")[0];
      assert.ok(known.has(target), `${path} -> ${href}`);
    }
  }
});
