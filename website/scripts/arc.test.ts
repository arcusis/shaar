// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { arcPage, versionLimits } from "../src/arc";
import { DocumentPage } from "../src/components/layout";
import { release } from "../src/content";

test("the limits for people who come from Arc were checked for the current release", () => {
  assert.equal(
    versionLimits.checkedFor,
    release.version,
    "Check every line of versionLimits in src/arc.ts against the new version, then set checkedFor.",
  );
});

test("the page names the limits before it asks anyone to import", () => {
  const { document } = parseHTML(DocumentPage(arcPage()));
  const callout = document.querySelector(".callout")?.textContent ?? "";
  for (const limit of ["public beta", "Apple silicon", "macOS 26", "no sync", "Windows"])
    assert.ok(callout.includes(limit), limit);
});

test("the script of another author is linked at one fixed commit", () => {
  const { document } = parseHTML(DocumentPage(arcPage()));
  const links = [...document.querySelectorAll('a[href*="arc-export"]')];
  assert.equal(links.length, 1);
  assert.match(links[0].getAttribute("href") ?? "", /\/tree\/[0-9a-f]{40}$/);
});
