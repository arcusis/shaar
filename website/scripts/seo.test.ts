// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { homePage } from "../src/components/home";
import { DocumentPage, Layout } from "../src/components/layout";
import { notFoundPage, Pages } from "../src/pages";

test("404 page tells search engines not to index it", () => {
  const document = parseHTML(Layout(notFoundPage, "")).document;
  assert.equal(document.querySelector('meta[name="robots"]')?.getAttribute("content"), "noindex");
  assert.equal(document.querySelector('link[rel="canonical"]'), null);
  assert.equal(document.querySelector('meta[property="og:url"]'), null);
});

const home = homePage();
const documents = [
  Layout(home, home.body),
  ...Pages("License", "Notice", "Third-party notices").map(DocumentPage),
].map((html) => parseHTML(html).document);

function texts(selector: string): string[] {
  return documents.map((document) => {
    const element = document.querySelector(selector);
    return element?.getAttribute("content") ?? element?.textContent ?? "";
  });
}

test("every page has its own title, short enough to be shown in full", () => {
  const titles = texts("title");
  assert.equal(new Set(titles).size, titles.length);
  for (const title of titles) assert.ok(title.length <= 60, `${title.length}: ${title}`);
});

test("every page has its own description", () => {
  const descriptions = texts('meta[name="description"]');
  assert.equal(new Set(descriptions).size, descriptions.length);
});

test("every page has one main heading", () => {
  for (const document of documents) assert.equal(document.querySelectorAll("h1").length, 1);
});

test("the title of the home page says what Shaar is", () => {
  for (const word of ["free", "open-source", "Mac", "browser", "Spaces"])
    assert.ok(home.title.includes(word), word);
});
