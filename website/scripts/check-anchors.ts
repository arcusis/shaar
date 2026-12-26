// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Check that links to a place in a long page land there.

import assert from "node:assert/strict";
import { type DevToolsSession, localTarget, withBrowserPage } from "./devtools";

const { origin } = localTarget(process.env.SITE_CHECK_ORIGIN ?? "http://localhost:8787");
// Chapters far down on long pages. Pictures that take their height late push them away.
const addresses = ["/handbook/#ai-agents", "/privacy/#ai-control", "/#extensions", "/#downloads"];
const screens = [
  { name: "desktop", width: 1280, height: 900 },
  { name: "phone", width: 390, height: 844 },
];
const tolerance = 2;

// Waits until the page has stood still for a second. Then it measures how far the page has to move
// to put the chapter where the browser wants it.
const distanceExpression = `(async () => {
  const pause = () => new Promise((resolve) => setTimeout(resolve, 100));
  const state = () => scrollY + "/" + document.documentElement.scrollHeight;
  const deadline = Date.now() + 15000;
  for (let last = state(), still = 0; still < 10; still++) {
    if (Date.now() > deadline) throw new Error("The page does not come to rest.");
    await pause();
    if (state() !== last) still = -1;
    last = state();
  }
  const landed = scrollY;
  document.getElementById(location.hash.slice(1)).scrollIntoView({ behavior: "instant" });
  return JSON.stringify({ landed, distance: Math.round(scrollY - landed) });
})()`;

async function checkAddress(
  page: DevToolsSession,
  address: string,
  screen: (typeof screens)[number],
) {
  const { name, width, height } = screen;
  await page.send("Emulation.setDeviceMetricsOverride", {
    width,
    height,
    deviceScaleFactor: 1,
    mobile: name === "phone",
  });
  // From an empty page, because a change of the fragment alone does not load a page again.
  await page.open("about:blank");
  await page.open(`${origin}${address}`);
  const { landed, distance } = JSON.parse(await page.evaluate(distanceExpression));
  assert.ok(landed > height, `${address} on a ${name} did not leave the top of the page`);
  assert.ok(
    Math.abs(distance) <= tolerance,
    `${address} on a ${name} lands ${distance} px away from the chapter`,
  );
}

await withBrowserPage(async (page) => {
  // A visitor who follows a link to a chapter has none of the pictures yet.
  await page.send("Network.enable");
  await page.send("Network.setCacheDisabled", { cacheDisabled: true });
  for (const screen of screens) {
    for (const address of addresses) await checkAddress(page, address, screen);
  }
});
console.log(`Chapter addresses land on their chapters: ${addresses.join(", ")}.`);
