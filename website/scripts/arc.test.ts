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

test("the page says how Spaces and tabs come over, and what does not", () => {
  const { document } = parseHTML(DocumentPage(arcPage()));
  const text = document.querySelector("main")?.textContent ?? "";
  for (const claim of [
    "Import… → Arc",
    "Nothing is copied before that",
    "Undo Import",
    "archived tabs, Easels, Notes and Boosts",
    "We tried this with sample data",
    "Shaar does not import passwords",
    "do not quit Shaar until the import is done",
  ])
    assert.ok(text.includes(claim), claim);
});
