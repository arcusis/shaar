// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Cabinet Grotesk and Switzer are Fontshare fonts under the ITF Free Font License, which allows
// self-hosting on our own site but not redistributing the files, so they are not committed to
// this public repository. The build downloads them into a git-ignored cache, checks each file
// against a pinned SHA-256, and serves them from the site's own origin. A missing or changed
// font fails the build.

import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { resolve } from "node:path";

// One request per family: the combined endpoint omits some families.
const fontshareCSS = ["cabinet-grotesk@1", "switzer@1"].map(
  (family) => `https://api.fontshare.com/v2/css?f[]=${family}&display=swap`,
);
const fontRequestTimeoutMs = 15_000;

export function fetchFontAsset(url: string, timeoutMs = fontRequestTimeoutMs): Promise<Response> {
  return fetch(url, { signal: AbortSignal.timeout(timeoutMs) });
}

export interface SiteFont {
  family: string;
  file: string;
  weight: string;
}

const families: Record<string, string> = {
  "Cabinet Grotesk": "cabinet-grotesk",
  Switzer: "switzer",
};

function isSiteFontManifest(value: unknown): value is SiteFont[] {
  if (!Array.isArray(value) || value.length !== Object.keys(families).length) return false;
  const validFaces = value.every(
    (face) =>
      face !== null &&
      typeof face === "object" &&
      Object.hasOwn(families, face.family) &&
      face.file === `${families[face.family]}.woff2` &&
      typeof face.weight === "string" &&
      /^\d{3} \d{3}$/.test(face.weight),
  );
  if (!validFaces) return false;
  const faces = value as SiteFont[];
  return (
    new Set(faces.map((face) => face.family)).size === faces.length &&
    Object.keys(families).every((family) => faces.some((face) => face.family === family))
  );
}

export function parseFaces(css: string): (SiteFont & { url: string })[] {
  const faces: (SiteFont & { url: string })[] = [];
  for (const block of css.split("@font-face").slice(1)) {
    const family = /font-family:\s*'([^']+)'/.exec(block)?.[1];
    const url = /url\('([^']+\.woff2)'\)/.exec(block)?.[1];
    const weight = /font-weight:\s*([^;]+);/.exec(block)?.[1]?.trim();
    const style = /font-style:\s*([^;]+);/.exec(block)?.[1]?.trim();
    if (!family || !Object.hasOwn(families, family) || !url || !weight || style !== "normal")
      continue;
    const resolvedUrl = url.startsWith("//") ? `https:${url}` : url;
    try {
      if (new URL(resolvedUrl).protocol !== "https:") continue;
    } catch {
      continue;
    }
    // The API lists the variable face (a weight range) next to static weights; keep the variable one.
    if (!weight.includes(" ")) continue;
    faces.push({
      family,
      weight,
      url: resolvedUrl,
      file: `${families[family]}.woff2`,
    });
  }
  return faces;
}

function isWoff2(data: Buffer): boolean {
  return (
    data.length >= 48 &&
    data.toString("ascii", 0, 4) === "wOF2" &&
    data.readUInt32BE(8) === data.length &&
    data.readUInt16BE(12) > 0 &&
    data.readUInt16BE(14) === 0 &&
    data.readUInt32BE(16) > 0 &&
    data.readUInt32BE(20) > 0 &&
    data.readUInt32BE(20) <= data.length - 48
  );
}

/** SHA-256 of each downloaded font file, so a changed or swapped file fails the build. */
export const fontPins: Record<string, string> = {
  "cabinet-grotesk.woff2": "8d5d1213c3913508dcf8b2c76c8c0a91a559529736fab33ad89a5c7030a1d8d9",
  "switzer.woff2": "d1bf801ffb1a6096def70a7c532255722ad87d948b13a8a586e342f7091f8ee4",
};

function assertPinnedFont(face: SiteFont, data: Buffer, pins: Record<string, string>): void {
  if (!isWoff2(data)) throw new Error(`Font is not WOFF2 for ${face.family}`);
  const expected = pins[face.file];
  if (!expected) throw new Error(`No pinned SHA-256 for ${face.file}`);
  const actual = createHash("sha256").update(data).digest("hex");
  if (actual !== expected)
    throw new Error(`Font ${face.file} changed: expected SHA-256 ${expected}, got ${actual}`);
}

async function readCachedFaces(
  cacheDirectory: string,
  pins: Record<string, string>,
): Promise<SiteFont[] | undefined> {
  const manifestPath = resolve(cacheDirectory, "fonts.json");
  if (!existsSync(manifestPath)) return undefined;
  try {
    const manifest: unknown = JSON.parse(await readFile(manifestPath, "utf8"));
    if (!isSiteFontManifest(manifest)) throw new Error("Cached font manifest has an invalid shape");
    for (const face of manifest)
      assertPinnedFont(face, await readFile(resolve(cacheDirectory, face.file)), pins);
    return manifest;
  } catch (error) {
    console.warn(`Discarding the font cache, downloading fonts again: ${String(error)}`);
    await rm(manifestPath, { force: true }).catch(() => undefined);
    return undefined;
  }
}

async function downloadFaces(
  cacheDirectory: string,
  pins: Record<string, string>,
): Promise<SiteFont[]> {
  let css = "";
  for (const url of fontshareCSS) {
    const response = await fetchFontAsset(url);
    if (!response.ok) throw new Error(`Fontshare CSS returned ${response.status}`);
    css += await response.text();
  }
  const parsed = parseFaces(css);
  const parsedFamilies = new Set(parsed.map((face) => face.family));
  if (Object.keys(families).some((family) => !parsedFamilies.has(family)))
    throw new Error("Fontshare CSS did not include all site font families");
  await mkdir(cacheDirectory, { recursive: true });
  const downloads: { face: SiteFont; data: Buffer }[] = [];
  for (const { url, ...face } of parsed) {
    const font = await fetchFontAsset(url);
    if (!font.ok) throw new Error(`Font download returned ${font.status} for ${face.family}`);
    const data = Buffer.from(await font.arrayBuffer());
    assertPinnedFont(face, data, pins);
    downloads.push({ face, data });
  }
  for (const { face, data } of downloads) await writeFile(resolve(cacheDirectory, face.file), data);
  const faces = downloads.map(({ face }) => face);
  await writeFile(resolve(cacheDirectory, "fonts.json"), JSON.stringify(faces, null, 2));
  return faces;
}

/**
 * Copies cached or freshly downloaded font files into `outputDirectory` and returns the faces it
 * wrote. Every file must match its pinned SHA-256; a missing or changed font throws, so the build
 * fails instead of shipping without the brand fonts.
 */
export async function prepareFonts(
  cacheDirectory: string,
  outputDirectory: string,
  pins: Record<string, string> = fontPins,
): Promise<SiteFont[]> {
  const faces =
    (await readCachedFaces(cacheDirectory, pins)) ?? (await downloadFaces(cacheDirectory, pins));
  await mkdir(outputDirectory, { recursive: true });
  for (const face of faces)
    await writeFile(
      resolve(outputDirectory, face.file),
      await readFile(resolve(cacheDirectory, face.file)),
    );
  return faces;
}

export function fontFaceCSS(faces: SiteFont[]): string {
  return faces
    .map(
      (face) =>
        `@font-face{font-family:"${face.family}";src:url("/assets/fonts/${face.file}") format("woff2");font-weight:${face.weight};font-style:normal;font-display:swap}`,
    )
    .join("\n");
}
