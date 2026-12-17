// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import { copyFile, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { prepareFonts } from "./fonts";

const source = fileURLToPath(new URL("../fonts/", import.meta.url));

test("build copies the pinned Arcusis Sans font and its OFL verbatim", async (t) => {
  const output = await mkdtemp(join(tmpdir(), "shaar-fonts-"));
  t.after(() => rm(output, { recursive: true, force: true }));
  await prepareFonts(source, output);
  assert.deepEqual(
    await readFile(join(output, "assets/fonts/ArcusisSans.woff2")),
    await readFile(join(source, "ArcusisSans.woff2")),
  );
  assert.deepEqual(
    await readFile(join(output, "licenses/ArcusisSans-OFL.txt")),
    await readFile(join(source, "OFL.txt")),
  );
});

test("missing or changed fonts and missing licenses fail the build", async (t) => {
  const root = await mkdtemp(join(tmpdir(), "shaar-fonts-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const output = join(root, "dist");
  const file = join(root, "ArcusisSans.woff2");
  await assert.rejects(prepareFonts(root, output), /ENOENT.*ArcusisSans/);
  await writeFile(file, "changed");
  await assert.rejects(prepareFonts(root, output), /ArcusisSans.woff2 changed/);
  await copyFile(join(source, "ArcusisSans.woff2"), file);
  await assert.rejects(prepareFonts(root, output), /ENOENT.*OFL.txt/);
});
