// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Build the website into dist/.

import { existsSync } from "node:fs";
import { copyFile, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";
import { HomePage, homePage } from "../src/components/home";
import { DocumentPage } from "../src/components/layout";
import { siteOrigin } from "../src/content";
import { notFoundPage, Pages } from "../src/pages";
import { sitemapXML } from "../src/sitemap";
import { prepareFonts } from "./fonts";
import { indexNowKey } from "./indexnow";
import { readPageDates } from "./page-dates";
import { websiteScreenAssets } from "./screen-assets";

const root = fileURLToPath(new URL("../", import.meta.url));
const repositoryRoot = resolve(root, "..");
const output = resolve(root, "dist");
const notice =
  "This Source Code Form is subject to the terms of the Mozilla Public\nLicense, v. 2.0. If a copy of the MPL was not distributed with this\nfile, You can obtain one at https://mozilla.org/MPL/2.0/.";

async function writeAsset(path: string, content: string): Promise<void> {
  const destination = resolve(output, path);
  await mkdir(resolve(destination, ".."), { recursive: true });
  await writeFile(destination, content);
}

await rm(output, { recursive: true, force: true });
await mkdir(resolve(output, "assets"), { recursive: true });
await mkdir(resolve(output, "licenses"), { recursive: true });

const license = await readFile(resolve(repositoryRoot, "LICENSE"), "utf8");
const projectNotice = await readFile(resolve(repositoryRoot, "NOTICE"), "utf8");
const thirdParty = await readFile(resolve(repositoryRoot, "THIRD_PARTY_NOTICES.md"), "utf8");
const pages = Pages(license, projectNotice, thirdParty);
await prepareFonts(resolve(root, "fonts"), output);

await writeAsset("index.html", HomePage());
for (const page of pages) await writeAsset(`${page.path.slice(1)}index.html`, DocumentPage(page));
await writeAsset("404.html", DocumentPage(notFoundPage));

await copyFile(
  resolve(repositoryRoot, ".github/assets/shaar-icon.png"),
  resolve(output, "assets/shaar-icon.png"),
);
for (const file of [
  "shaar.webp",
  "shaar-small.webp",
  "shaar-social.jpg",
  "arcusis-logo-green.svg",
]) {
  await copyFile(resolve(root, "art", file), resolve(output, "assets", file));
}
await mkdir(resolve(output, "assets/screens"), { recursive: true });
for (const file of websiteScreenAssets()) {
  const fresh = resolve(root, "screens", file);
  const source = existsSync(fresh) ? fresh : resolve(repositoryRoot, ".github/assets", file);
  await copyFile(source, resolve(output, "assets/screens", file));
}
await writeAsset(
  "assets/shaar-logo.svg",
  `<!-- ${notice} -->\n${await readFile(resolve(repositoryRoot, "Branding/shaar-logo.svg"), "utf8")}`,
);
await copyFile(resolve(root, "src/styles.css"), resolve(output, "assets/styles.css"));

for (const [family, file, name] of [
  ["geist-mono", "geist-mono-latin-wght-normal.woff2", "geist-mono.woff2"],
]) {
  await copyFile(
    resolve(root, `node_modules/@fontsource-variable/${family}/files/${file}`),
    resolve(output, `assets/${name}`),
  );
  const licenseName = "Geist-Mono";
  await copyFile(
    resolve(root, `node_modules/@fontsource-variable/${family}/LICENSE`),
    resolve(output, `licenses/${licenseName}-OFL.txt`),
  );
}
await writeAsset("licenses/MPL-2.0.txt", license);

await build({
  entryPoints: {
    client: resolve(root, "src/site-client.ts"),
    home: resolve(root, "src/client.ts"),
  },
  outdir: resolve(output, "assets"),
  bundle: true,
  minify: true,
  format: "iife",
  entryNames: "[name]",
  target: "es2022",
  banner: { js: `/* ${notice} */` },
});

// Cloudflare injects its own scripts into HTML unless Cache-Control says no-transform. The same
// directive turns off compression at the edge, so assets go back to the Cloudflare default.
// dist/_headers is the single source of truth for security and cache headers: Cloudflare Static
// Assets applies it to directly served responses as well as ASSETS.fetch responses.
await writeAsset(
  "_headers",
  `/*
  Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self'; font-src 'self'; connect-src 'none'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'
  X-Content-Type-Options: nosniff
  Referrer-Policy: strict-origin-when-cross-origin
  Permissions-Policy: camera=(), microphone=(), geolocation=()
  X-Frame-Options: DENY
  Strict-Transport-Security: max-age=31536000; includeSubDomains
  Cache-Control: public, max-age=0, must-revalidate, no-transform

/assets/*
  ! Cache-Control
  Cache-Control: public, max-age=0, must-revalidate
`,
);
await writeAsset("robots.txt", `User-agent: *\nAllow: /\nSitemap: ${siteOrigin}/sitemap.xml\n`);
const pageDates = readPageDates();
await writeAsset(
  "sitemap.xml",
  sitemapXML([homePage(), ...pages], (path) => pageDates[path].changed),
);
await writeAsset(`${indexNowKey}.txt`, indexNowKey);
console.log(`Built ${pages.length + 2} pages into website/dist/ (including 404).`);
