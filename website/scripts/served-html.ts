// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Find scripts in a served page that the build did not put there.

import { parseHTML } from "linkedom";

// Cloudflare adds its scripts only to page requests that look like they come from a browser.
export const browserHeaders = {
  Accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
  "Accept-Language": "en-US,en;q=0.9",
  "User-Agent":
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36",
};

const siteScripts = new Set(["/assets/client.js", "/assets/home.js"]);

/** Every script in a served page that the build did not put there, inline scripts included. Structured data does not run. */
export function unexpectedScripts(html: string): string[] {
  return [
    ...parseHTML(html).document.querySelectorAll('script:not([type="application/ld+json"])'),
  ].flatMap((script) => {
    const source = script.getAttribute("src");
    if (source === null) return [`inline: ${(script.textContent ?? "").trim().slice(0, 80)}`];
    return siteScripts.has(source) ? [] : [source];
  });
}
