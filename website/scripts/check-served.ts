// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Check the pages and assets as a running server delivers them.

import assert from "node:assert/strict";
import { browserHeaders, unexpectedScripts } from "./served-html";

const origin = process.env.SITE_CHECK_ORIGIN ?? "http://localhost:8787";
const paths = [
  "/",
  "/download/",
  "/handbook/",
  "/arc-alternative/",
  "/changelog/",
  "/building/",
  "/privacy/",
  "/website-terms/",
  "/legal/",
  "/terms/",
  "/copyright/",
  "/verification/",
  "/license/",
  "/notice/",
];

function assertSecurityHeaders(response: Response, path: string): void {
  const csp = response.headers.get("content-security-policy") ?? "";
  assert.match(csp, /script-src 'self'/, path);
  assert.match(csp, /frame-ancestors 'none'/, path);
  assert.equal(response.headers.get("x-content-type-options"), "nosniff", path);
  assert.equal(response.headers.get("referrer-policy"), "strict-origin-when-cross-origin", path);
  assert.equal(
    response.headers.get("permissions-policy"),
    "camera=(), microphone=(), geolocation=()",
    path,
  );
  assert.equal(response.headers.get("x-frame-options"), "DENY", path);
  assert.equal(
    response.headers.get("strict-transport-security"),
    "max-age=31536000; includeSubDomains",
    path,
  );
}

function fetchPage(path: string, init?: RequestInit): Promise<Response> {
  return fetch(`${origin}${path}`, { ...init, headers: browserHeaders });
}

// Cloudflare must not change pages: no-transform asks it not to, and the HTML shows whether it did.
async function readUnchangedPage(response: Response, path: string): Promise<string> {
  const html = await response.text();
  assert.deepEqual(unexpectedScripts(html), [], `${path} contains scripts the site does not ship`);
  assert.match(response.headers.get("cache-control") ?? "", /\bno-transform\b/, path);
  return html;
}

for (const path of paths) {
  const response = await fetchPage(path);
  assert.equal(response.status, 200, path);
  assert.match(response.headers.get("content-type") ?? "", /text\/html/, path);
  assertSecurityHeaders(response, path);
  assert.match(await readUnchangedPage(response, path), /<h1[ >]/, path);
}
const redirect = await fetch(`${origin}/download`, { redirect: "manual" });
assert.equal(redirect.status, 307);
assert.equal(new URL(redirect.headers.get("location") ?? "", origin).pathname, "/download/");
await redirect.body?.cancel();
const missingPath = "/this-page-does-not-exist/";
const missing = await fetchPage(missingPath);
assert.equal(missing.status, 404);
assert.match(await readUnchangedPage(missing, missingPath), /Page not found/);
assertSecurityHeaders(missing, missingPath);
for (const path of ["/404", "/404/", "/404.html"]) {
  const explicitNotFound = await fetchPage(path, { redirect: "manual" });
  assert.equal(explicitNotFound.status, 404, path);
  assert.match(await readUnchangedPage(explicitNotFound, path), /Page not found/, path);
  assertSecurityHeaders(explicitNotFound, path);
}
const appcast = await fetch(`${origin}/appcast.xml`);
assert.equal(appcast.status, 404, "The website must not serve a replacement appcast.");
await appcast.body?.cancel();
for (const path of [
  "/assets/client.js",
  "/assets/home.js",
  "/assets/styles.css",
  "/assets/shaar-logo.svg",
  "/assets/shaar.webp",
  "/assets/shaar-small.webp",
  "/assets/shaar-social.jpg",
  "/assets/arcusis-logo-green.svg",
  "/assets/fonts/ArcusisSans.woff2",
  "/assets/fonts/ArcusisSans-Italic.woff2",
  "/licenses/ArcusisSans-OFL.txt",
  "/assets/geist-mono.woff2",
  "/assets/screens/page-arcusis.webp",
  "/robots.txt",
  "/sitemap.xml",
]) {
  const response = await fetch(`${origin}${path}`);
  assert.equal(response.status, 200, path);
  assertSecurityHeaders(response, path);
  if (path.startsWith("/assets/")) {
    // Without this, assets would lose compression along with the pages.
    assert.doesNotMatch(response.headers.get("cache-control") ?? "", /no-transform/, path);
    // Unhashed asset URLs must revalidate rather than advertise immutable long-term caching.
    assert.doesNotMatch(response.headers.get("cache-control") ?? "", /\bimmutable\b/i, path);
  }
  const data = Buffer.from(await response.arrayBuffer());
  assert.ok(data.length > 0, `Empty asset at ${path}`);
  if (path.endsWith(".webp")) {
    assert.equal(data.toString("ascii", 0, 4), "RIFF", path);
    assert.equal(data.toString("ascii", 8, 12), "WEBP", path);
  }
}
console.log(
  `Wrangler HTTP checks passed: ${paths.length} pages without added scripts, headers, assets, directory redirect, 404, and appcast boundary.`,
);
