// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { createHash } from "node:crypto";
import { copyFile, mkdir, readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";

const sha256 = "35b69a1fa51736db86e52209d76364c68e80a7e400b06885da1e4297d6d143fd";

export async function prepareFonts(source: string, output: string): Promise<void> {
  const font = await readFile(resolve(source, "ArcusisSans.woff2"));
  if (createHash("sha256").update(font).digest("hex") !== sha256)
    throw new Error(
      "ArcusisSans.woff2 changed. Verify the font and its license before updating the SHA-256 pin.",
    );
  await mkdir(resolve(output, "assets/fonts"), { recursive: true });
  await mkdir(resolve(output, "licenses"), { recursive: true });
  await copyFile(resolve(source, "OFL.txt"), resolve(output, "licenses/ArcusisSans-OFL.txt"));
  await writeFile(resolve(output, "assets/fonts/ArcusisSans.woff2"), font);
}
