// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { HomePage } from "../src/components/home";
import { DocumentPage } from "../src/components/layout";
import { siteOrigin } from "../src/content";
import { notFoundPage, Pages } from "../src/pages";

test("every generated page has a language, title, description, canonical URL (when indexable), and main landmark", () => {
  const rendered = [
    { html: HomePage(), indexable: true },
    ...Pages("License", "Notice", "Third-party notices").map((page) => ({
      html: DocumentPage(page),
      indexable: true,
    })),
    { html: DocumentPage(notFoundPage), indexable: false },
  ];

  for (const { html, indexable } of rendered) {
    const document = parseHTML(html).document;
    const canonical = document.querySelector('link[rel="canonical"]');
    assert.equal(document.documentElement.getAttribute("lang"), "en");
    assert.ok(document.querySelector("title")?.textContent?.trim());
    assert.ok(document.querySelector('meta[name="description"]')?.getAttribute("content"));
    if (indexable) assert.ok(canonical?.getAttribute("href")?.startsWith(siteOrigin));
    else assert.equal(canonical, null);
    assert.equal(document.querySelectorAll("main").length, 1);
  }
});

test("preformatted text and scrolling tables can receive keyboard focus", () => {
  for (const page of Pages("License", "Notice", "Third-party notices")) {
    const document = parseHTML(DocumentPage(page)).document;
    for (const region of document.querySelectorAll("pre, .legal-table-scroll"))
      assert.equal(region.getAttribute("tabindex"), "0", page.path);
  }
});

test("only the home page loads the home interaction bundle", () => {
  const home = parseHTML(HomePage()).document;
  const documentPage = parseHTML(
    DocumentPage(Pages("License", "Notice", "Third-party")[0]),
  ).document;

  assert.ok(home.querySelector('script[src="/assets/home.js"]'));
  assert.equal(documentPage.querySelector('script[src="/assets/home.js"]'), null);
  assert.ok(documentPage.querySelector('script[src="/assets/client.js"]'));
});
