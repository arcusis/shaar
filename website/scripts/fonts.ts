// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Copy the site fonts into the build after checking their checksums.

import { createHash } from "node:crypto";
import { copyFile, mkdir, readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";

const sums = {
  "ArcusisSans.woff2": "ab000435b388e20efaec1469ecc1c5c9a1c879c23bb167fd49df6cfb05351a76",
  "ArcusisSans-Italic.woff2": "17e64f5c42df336323d0a0e68b260e3b2d2e50059e462d73cd1ca379f16bb4b6",
};

async function readPinnedFont(source: string, file: string, sha256: string): Promise<Buffer> {
  const font = await readFile(resolve(source, file));
  if (createHash("sha256").update(font).digest("hex") !== sha256)
    throw new Error(
      `${file} changed. Verify the font and its license before updating the SHA-256 pin.`,
    );
  return font;
}

export async function prepareFonts(source: string, output: string): Promise<void> {
  const fonts = await Promise.all(
    Object.entries(sums).map(
      async ([file, sha256]) => [file, await readPinnedFont(source, file, sha256)] as const,
    ),
  );
  await mkdir(resolve(output, "assets/fonts"), { recursive: true });
  await mkdir(resolve(output, "licenses"), { recursive: true });
  await copyFile(resolve(source, "OFL.txt"), resolve(output, "licenses/ArcusisSans-OFL.txt"));
  for (const [file, font] of fonts) await writeFile(resolve(output, "assets/fonts", file), font);
}
