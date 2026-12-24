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

const files = ["ArcusisSans.woff2", "ArcusisSans-Italic.woff2"];

test("build copies the pinned Arcusis Sans fonts and their OFL verbatim", async (t) => {
  const output = await mkdtemp(join(tmpdir(), "shaar-fonts-"));
  t.after(() => rm(output, { recursive: true, force: true }));
  await prepareFonts(source, output);
  for (const file of files) {
    assert.deepEqual(
      await readFile(join(output, "assets/fonts", file)),
      await readFile(join(source, file)),
    );
  }
  assert.deepEqual(
    await readFile(join(output, "licenses/ArcusisSans-OFL.txt")),
    await readFile(join(source, "OFL.txt")),
  );
});

test("missing or changed fonts and missing licenses fail the build", async (t) => {
  const root = await mkdtemp(join(tmpdir(), "shaar-fonts-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const output = join(root, "dist");
  await assert.rejects(prepareFonts(root, output), /ENOENT.*ArcusisSans/);
  for (const file of files) await copyFile(join(source, file), join(root, file));
  for (const file of files) {
    await writeFile(join(root, file), "changed");
    await assert.rejects(prepareFonts(root, output), new RegExp(`${file} changed`));
    await copyFile(join(source, file), join(root, file));
  }
  await assert.rejects(prepareFonts(root, output), /ENOENT.*OFL.txt/);
});
