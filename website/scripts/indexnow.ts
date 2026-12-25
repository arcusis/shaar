// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Tell search engines which pages changed since a given day.

import { fileURLToPath } from "node:url";
import { parseHTML } from "linkedom";
import { siteOrigin } from "../src/content";

/** Not a secret: the build writes it to a file on the site, where the search engines look for it. */
export const indexNowKey = "shaar-arcusis-com";

const endpoint = "https://api.indexnow.org/indexnow";

/** The addresses in a sitemap that changed on the day `since` or later. */
export function changedAddresses(sitemap: string, since: string): string[] {
  const { document } = parseHTML(sitemap);
  return [...document.querySelectorAll("url")]
    .filter((entry) => (entry.querySelector("lastmod")?.textContent ?? "") >= since)
    .map((entry) => entry.querySelector("loc")?.textContent ?? "");
}

export function indexNowMessage(addresses: string[]): object {
  return {
    host: new URL(siteOrigin).host,
    key: indexNowKey,
    keyLocation: `${siteOrigin}/${indexNowKey}.txt`,
    urlList: addresses,
  };
}

async function readLive(path: string): Promise<string> {
  const response = await fetch(`${siteOrigin}${path}`);
  if (!response.ok) throw new Error(`${siteOrigin}${path} answered ${response.status}.`);
  return response.text();
}

async function main(): Promise<void> {
  const [since = "", ...options] = process.argv.slice(2);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(since)) {
    throw new Error("Usage: pnpm indexnow <day of the last deploy, YYYY-MM-DD> [--send]");
  }
  const addresses = changedAddresses(await readLive("/sitemap.xml"), since);
  console.log(addresses.length ? addresses.join("\n") : `No page changed since ${since}.`);
  if (!addresses.length) return;
  if (!options.includes("--send")) {
    console.log("Nothing was sent. Add --send to send these addresses.");
    return;
  }
  const liveKey = await readLive(`/${indexNowKey}.txt`);
  if (liveKey.trim() !== indexNowKey) throw new Error("The live site has another IndexNow key.");
  const response = await fetch(endpoint, {
    method: "POST",
    headers: { "Content-Type": "application/json; charset=utf-8" },
    body: JSON.stringify(indexNowMessage(addresses)),
  });
  if (!response.ok) throw new Error(`IndexNow answered ${response.status}.`);
  console.log(`Sent ${addresses.length} addresses. IndexNow answered ${response.status}.`);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await main();
