// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { homePage } from "../src/components/home";
import { DocumentPage, Layout } from "../src/components/layout";
import { release, type SitePage, siteOrigin } from "../src/content";
import { notFoundPage, Pages } from "../src/pages";
import { structuredDataScript } from "../src/structured-data";
import { unexpectedScripts } from "./served-html";

type Entry = Record<string, unknown>;

const home = homePage();
const pages = Pages("", "", "");

function graphOf(html: string): Entry[] {
  const scripts = parseHTML(html).document.querySelectorAll('script[type="application/ld+json"]');
  assert.ok(scripts.length <= 1);
  return [...scripts].flatMap((script) => JSON.parse(script.textContent ?? "")["@graph"]);
}

function entry(graph: Entry[], type: string): Entry | undefined {
  return graph.find((candidate) => candidate["@type"] === type);
}

test("the home page describes Shaar, its maker and the site", () => {
  const graph = graphOf(Layout(home, home.body));
  const application = entry(graph, "SoftwareApplication");
  assert.equal(application?.softwareVersion, release.version);
  assert.deepEqual(application?.offers, { "@type": "Offer", price: "0", priceCurrency: "USD" });
  assert.equal(entry(graph, "Organization")?.legalName, "Arcusis LTD");
  assert.equal(entry(graph, "Organization")?.logo, `${siteOrigin}/assets/shaar-icon.png`);
  assert.equal(entry(graph, "WebSite")?.name, "Shaar");
});

test("Arcusis has one identifier, and Shaar keeps its own", () => {
  const maker = "https://arcusis.com/#organization";
  const documents = [Layout(home, home.body), ...pages.map(DocumentPage)];
  for (const graph of documents.map(graphOf)) {
    const organization = entry(graph, "Organization");
    const website = entry(graph, "WebSite");
    const application = entry(graph, "SoftwareApplication");
    const publishers = [website, application].flatMap((item) => (item ? [item.publisher] : []));
    for (const publisher of publishers) assert.deepEqual(publisher, { "@id": maker });
    assert.equal(organization?.["@id"], publishers.length ? maker : undefined);
    if (organization) assert.equal(organization.url, "https://arcusis.com/");
    if (website) assert.equal(website["@id"], `${siteOrigin}/#website`);
    if (application) assert.equal(application["@id"], `${siteOrigin}/#app`);
  }
});

test("every page names its own address on this site as canonical", () => {
  for (const page of [home, ...pages]) {
    const { document } = parseHTML(Layout(page, page.body));
    const canonical = document.querySelector('link[rel="canonical"]')?.getAttribute("href");
    assert.equal(canonical, `${siteOrigin}${page.path}`);
  }
});

test("the download page gives the file and size that it shows", () => {
  const page = pages.find(({ path }) => path === "/download/");
  assert.ok(page);
  const application = entry(graphOf(DocumentPage(page)), "SoftwareApplication");
  assert.equal(application?.downloadUrl, release.dmg.url);
  assert.equal(application?.fileSize, release.dmg.size);
  assert.ok(page.body.includes(release.dmg.url) && page.body.includes(release.dmg.size));
});

test("every document page shows the same way back that its data gives", () => {
  for (const page of pages) {
    const html = DocumentPage(page);
    const items = entry(graphOf(html), "BreadcrumbList")?.itemListElement as Entry[];
    const shown = [...parseHTML(html).document.querySelectorAll(".breadcrumbs li")];
    assert.deepEqual(
      items.map(({ name }) => name),
      shown.map((item) => item.textContent),
      page.path,
    );
    assert.equal(shown.at(-1)?.getAttribute("aria-current"), "page", page.path);
  }
});

test("no page claims a rating, and the not-found page has no data", () => {
  const all = [Layout(home, home.body), ...pages.map(DocumentPage)].join("");
  assert.doesNotMatch(all, /aggregateRating|"@type":"Review"/);
  assert.deepEqual(graphOf(DocumentPage(notFoundPage)), []);
});

test("text in the data cannot end its script element", () => {
  const page: SitePage = { ...home, description: "</script><script>alert(1)</script>" };
  const script = structuredDataScript(page);
  assert.equal(script.match(/<\/script>/g)?.length, 1);
  assert.equal(entry(graphOf(script), "SoftwareApplication")?.description, page.description);
});

test("the check of served pages accepts data but no inline script", () => {
  assert.deepEqual(unexpectedScripts('<script type="application/ld+json">{}</script>'), []);
  assert.equal(unexpectedScripts("<script>track()</script>").length, 1);
});
