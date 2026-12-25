// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync, statSync } from "node:fs";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { HomePage } from "../src/components/home";
import { tourCards, tourFeatures } from "../src/components/tour";
import { websiteScreenAssets } from "./screen-assets";

// Pictures with the logo, slogan or type that Arcusis had before its 2027 brand.
const formerPictures = new Map([
  ["198aa582a1cc75b426f611c74cde781e67da377f0b3c91e4dfb4b6e8c7bd0016", "page-arcusis.webp"],
  ["9d8dfabf1cbef0238077ef21fdee2f9593cdbd003de1359798e5cabbb7dd2c7b", "command-t.webp"],
  ["752a5ac177276ae6054922592bb7149ea111b384d0f08c4ea4f2f1a0b180cf16", "hebrew-window.webp"],
  ["776495525b90ceb97080dc8ead2ee0b818505b5e7d82825a00bc596a1bc84aa4", "extensions.webp"],
  ["c604b8907b71a4ddebd521f2dc3ba18aa1c329d453d66a01eb4c8acb341981a3", "site-controls.webp"],
  ["38e060ee35353f28fb41cb587b54969b5a2d22c0001d55cd5a0583674833b448", "https-first-warning.webp"],
  ["dda4f20fd0a7f474ac41dab4af41408bdc16b17bf197105901a572b2a5ea2c17", "fav-arcusis.png"],
]);

function screen(file: string): Buffer {
  return readFileSync(new URL(`../screens/${file}`, import.meta.url));
}

function sumOf(content: Buffer): string {
  return createHash("sha256").update(content).digest("hex");
}

test("no page shows a picture with the former look of Arcusis", () => {
  for (const file of websiteScreenAssets()) {
    assert.equal(formerPictures.get(sumOf(screen(file))), undefined, file);
  }
});

test("the manifest describes the pictures that are in the folder", () => {
  const { images } = JSON.parse(screen("manifest.json").toString());
  for (const { file, bytes, sha256, pixelSize } of images) {
    const picture = screen(file);
    assert.equal(picture.length, bytes, file);
    assert.equal(sumOf(picture), sha256, file);
    // The size of a PNG is at a fixed place in its header.
    const size = { width: picture.readUInt32BE(16), height: picture.readUInt32BE(20) };
    assert.deepEqual(size, pixelSize, file);
  }
});

test("site build includes only screenshots referenced by page content", () => {
  const assets = websiteScreenAssets();

  assert.equal(assets.length, new Set(assets).size);
  assert.ok(assets.includes("spaces.webp"));
  assert.ok(assets.includes("page-arcusis.webp"));
  assert.ok(assets.includes("fav-arcusis.png"));
  assert.ok(!assets.includes("hero.png"));
  assert.ok(!assets.includes("page-arcusis.png"));
  assert.ok(!assets.includes("page-github.png"));
  for (const feature of [...tourFeatures, ...tourCards]) {
    assert.ok(!feature.shot || assets.includes(feature.shot.file), feature.id);
  }
});

test("homepage tour uses WebP screenshots that are smaller than their PNG", () => {
  const home = HomePage();
  assert.equal(home.includes("REFERENCE CAPTURE"), false);
  assert.equal(home.includes("capture pending"), false);
  const seen = new Set<string>();

  for (const feature of [...tourFeatures, ...tourCards]) {
    const shot = feature.shot;
    if (!shot || seen.has(shot.file)) continue;
    seen.add(shot.file);
    assert.ok(shot.file.endsWith(".webp"), feature.id);
    assert.ok(home.includes(`/assets/screens/${shot.file}`), feature.id);
    const webpSize = statSync(
      fileURLToPath(new URL(`../screens/${shot.file}`, import.meta.url)),
    ).size;
    const png = shot.file.replace(/\.webp$/, ".png");
    const pngSize = statSync(fileURLToPath(new URL(`../screens/${png}`, import.meta.url))).size;
    assert.ok(webpSize < pngSize, `${shot.file} should be smaller than ${png}`);
  }
});
