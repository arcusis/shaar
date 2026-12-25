// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { parseHTML } from "linkedom";
import { HomePage } from "../src/components/home";
import { DocumentPage } from "../src/components/layout";
import { arcusisUrl } from "../src/content";
import { notFoundPage, Pages } from "../src/pages";

const pages = new Map([
  ["/", HomePage()],
  ...[...Pages("", "", ""), notFoundPage].map((page): [string, string] => [
    page.path,
    DocumentPage(page),
  ]),
]);

function documentOf(html: string): Document {
  return parseHTML(html).document;
}

test("the footer of every page links to the company behind Shaar", () => {
  assert.equal(arcusisUrl, "https://arcusis.com/");
  for (const [path, html] of pages) {
    const links = documentOf(html).querySelectorAll(`.site-footer a[href="${arcusisUrl}"]`);
    assert.equal(links.length, 1, path);
    const [link] = links;
    assert.equal(link.textContent?.trim(), "The company behind Shaar", path);
    assert.equal(link.querySelector("img")?.getAttribute("alt"), "Arcusis", path);
    assert.equal(link.closest("[hidden], [inert], [aria-hidden]"), null, path);
    assert.equal(link.hasAttribute("tabindex"), false, path);
  }
});

test("headers keep to Shaar and do not link to the company", () => {
  for (const [path, html] of pages) {
    const headers = documentOf(html).querySelectorAll(".site-header, .hero-nav-bar");
    assert.ok(headers.length, path);
    for (const header of headers) {
      assert.equal(header.querySelector(`a[href^="${arcusisUrl}"]`), null, path);
    }
  }
});

test("every link to the website of the company uses one address", () => {
  for (const [path, html] of pages) {
    for (const link of documentOf(html).querySelectorAll("a[href]")) {
      const url = new URL(link.getAttribute("href") ?? "", "https://shaar.arcusis.com");
      if (!/^(www\.)?arcusis\.com$/.test(url.hostname)) continue;
      assert.equal(link.getAttribute("href"), arcusisUrl, path);
    }
  }
});

test("the link to the company is large enough to press and keeps the focus outline", () => {
  const styles = readFileSync(new URL("../src/styles.css", import.meta.url), "utf8");
  assert.match(styles, /\n:focus-visible\s*\{[^}]*outline:\s*3px solid var\(--focus\)/);
  assert.match(styles, /\.footer-parent\s*\{[^}]*min-height:\s*var\(--target\)/);
  assert.doesNotMatch(styles, /\.footer-parent[^{]*\{[^}]*outline:/);
});

test("no page shows a former slogan of the company", () => {
  for (const [path, html] of pages) {
    assert.doesNotMatch(html, /not just another software company|guided by history/i, path);
  }
});
