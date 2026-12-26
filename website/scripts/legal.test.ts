// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { Footer } from "../src/components/navigation";
import { appcast } from "../src/content";
import { privacyEffective } from "../src/legal/shared";
import { Pages } from "../src/pages";
import { sitemapXML } from "../src/sitemap";

const pages = Pages("License", "Notice", "Third-party notices");
const byPath = (path: string) => pages.find((page) => page.path === path);
const legalPaths = ["/legal/", "/privacy/", "/terms/", "/website-terms/", "/copyright/"];

test("legal hub and every legal document exist and keep /privacy/", () => {
  for (const path of legalPaths) {
    assert.ok(byPath(path), path);
  }
  const sitemap = sitemapXML(pages, () => "2026-12-24");
  for (const path of legalPaths) {
    assert.ok(sitemap.includes(`${path}</loc>`), path);
  }
});

test("hub links every legal document", () => {
  const document = parseHTML(`<main>${byPath("/legal/")?.body}</main>`).document;
  const hrefs = [...document.querySelectorAll("a")].map((link) => link.getAttribute("href"));
  for (const path of legalPaths.slice(1)) assert.ok(hrefs.includes(path), path);
});

test("footer links the legal hub and each document", () => {
  const document = parseHTML(Footer()).document;
  const hrefs = [...document.querySelectorAll("footer a")].map((link) => link.getAttribute("href"));
  for (const path of legalPaths) {
    assert.ok(hrefs.includes(path), path);
  }
});

test("privacy policy names both editions and the update feed only for the website download", () => {
  const body = byPath("/privacy/")?.body ?? "";
  assert.match(body, /Mac App Store/);
  assert.match(body, /Website Download Edition/);
  assert.ok(body.includes(appcast));
  assert.match(body, /Data Not Collected/);
});

test("privacy policy says what an AI program can do and how to stop it", () => {
  const { document } = parseHTML(`<main>${byPath("/privacy/")?.body}</main>`);
  const start = document.querySelector("#ai-control");
  assert.ok(start);
  const texts: string[] = [];
  for (let part = start.nextElementSibling; part; part = part.nextElementSibling) {
    if (/^H[23]$/.test(part.tagName)) break;
    texts.push(part.textContent ?? "");
  }
  const section = texts.join(" ");
  for (const claim of [
    "off until you turn on “Let AI agents use Shaar”",
    "every program that runs under your macOS user account",
    "a password that is in a password field",
    "change and delete folders, favorites and Spaces",
    "can also open Shaar when it is closed",
    "does not ask you before any of these steps",
    "whether the pointer of agents is shown",
    "Private windows are not available",
    "may send it to its publisher",
    "“Stop AI in this tab”",
  ]) {
    assert.ok(section.includes(claim), claim);
  }
});

test("privacy policy says how long history is kept", () => {
  assert.ok(
    byPath("/privacy/")?.body.includes(
      "Shaar keeps your browsing history and closed tabs for one year, unless you choose three months or no limit",
    ),
  );
});

test("privacy policy says what websites can save in a private window", () => {
  const { document } = parseHTML(`<main>${byPath("/privacy/")?.body}</main>`);
  const text = document.querySelector("#private-windows")?.nextElementSibling?.textContent ?? "";
  for (const claim of [
    "erased when the last private window of that profile closes",
    "Websites can save cookies and site data in this temporary profile until then",
    "only the websites that you allow",
    "blocks third-party cookies in private windows",
  ]) {
    assert.ok(text.includes(claim), claim);
  }
});

test("changelog announces the change of the privacy policy with its date", () => {
  const { document } = parseHTML(`<main>${byPath("/changelog/")?.body}</main>`);
  const link = document.querySelector('a[href="/privacy/#ai-control"]');
  assert.ok(link?.closest("p")?.textContent?.includes(`changed on ${privacyEffective}`));
  assert.ok(byPath("/privacy/")?.body.includes(`Effective ${privacyEffective}.`));
});

test("handbook links the privacy policy for AI agents", () => {
  const { document } = parseHTML(`<main>${byPath("/handbook/")?.body}</main>`);
  assert.ok(document.querySelector("#ai-agents"));
  assert.ok(document.querySelector('a[href="/privacy/#ai-control"]'));
});

test("terms point the Mac App Store edition to Apple's Standard EULA", () => {
  const body = byPath("/terms/")?.body ?? "";
  assert.ok(body.includes("https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"));
  assert.match(body, /Mozilla Public License 2\.0/);
});

test("privacy policy says which pages open in the web engine of macOS and where their data is", () => {
  const body = byPath("/privacy/")?.body ?? "";
  assert.match(body, /opens some websites with protected video[^<]*in WebKit/);
  assert.ok(body.includes("<code>~/Library/WebKit/com.arcusis.browser</code>"));
});

test("copyright page credits Arcusis LTD, MPL-2.0, Chromium and the tracker list", () => {
  const body = byPath("/copyright/")?.body ?? "";
  for (const text of [
    "Arcusis LTD",
    "MPL-2.0",
    "Chromium",
    "CC BY-SA 3.0",
    "Shaar → About Shaar → Acknowledgements",
  ]) {
    assert.ok(body.includes(text), text);
  }
  assert.ok(
    body.includes(
      'href="https://github.com/arcusis/shaar/blob/production/THIRD_PARTY_NOTICES.md#built-in-framework-devtools">license texts</a>',
    ),
  );
});

test("legal pages link only to internal pages that exist", () => {
  // The homepage is built separately from Pages().
  const known = new Set(["/", ...pages.map((page) => page.path)]);
  for (const path of legalPaths) {
    const document = parseHTML(`<main>${byPath(path)?.body}</main>`).document;
    for (const link of document.querySelectorAll("a")) {
      const href = link.getAttribute("href") ?? "";
      if (!href.startsWith("/") || href.startsWith("/licenses/")) continue;
      const target = href.split("#")[0];
      assert.ok(known.has(target), `${path} -> ${href}`);
    }
  }
});

test("legal documents name Israeli law and the minimum age of 13", () => {
  for (const path of ["/terms/", "/website-terms/"]) {
    assert.match(byPath(path)?.body ?? "", /laws of the State of Israel/, path);
  }
  assert.match(byPath("/website-terms/")?.body ?? "", /at least 13 years old/);
  assert.match(byPath("/privacy/")?.body ?? "", /under the age of 13/);
});

test("copyright page reproduces the Chromium license", () => {
  const body = byPath("/copyright/")?.body ?? "";
  assert.ok(body.includes("Copyright 2015 The Chromium Authors"));
  assert.ok(body.includes("Neither the name of Google LLC"));
});

test("both credit lines identify the shipped fonts and link their licenses", () => {
  for (const path of ["/copyright/", "/license/"]) {
    const body = byPath(path)?.body;
    assert.ok(body);
    const { document } = parseHTML(body);
    const credit = document.querySelector('a[href="/licenses/ArcusisSans-OFL.txt"]')?.closest("p");
    assert.ok(credit);
    assert.ok(
      credit.textContent?.includes(
        "Arcusis Sans (Copyright 2015 The Rubik Project Authors) under the SIL Open Font License 1.1",
      ),
    );
    assert.ok(credit.textContent?.includes("Geist Mono by Vercel"));
    assert.ok(credit.querySelector('a[href="/licenses/Geist-Mono-OFL.txt"]'));
    assert.doesNotMatch(body, /Cabinet Grotesk|Switzer\b|Fontshare/i);
  }
});
