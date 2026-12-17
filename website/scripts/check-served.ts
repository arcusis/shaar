// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";

const origin = process.env.SITE_CHECK_ORIGIN ?? "http://localhost:8787";
const paths = [
  "/",
  "/download/",
  "/handbook/",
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
  assert.match(response.headers.get("content-security-policy") ?? "", /script-src 'self'/, path);
  assert.equal(response.headers.get("x-content-type-options"), "nosniff", path);
  assert.equal(response.headers.get("referrer-policy"), "strict-origin-when-cross-origin", path);
  assert.equal(
    response.headers.get("permissions-policy"),
    "camera=(), microphone=(), geolocation=()",
    path,
  );
}

for (const path of paths) {
  const response = await fetch(`${origin}${path}`);
  assert.equal(response.status, 200, path);
  assert.match(response.headers.get("content-type") ?? "", /text\/html/, path);
  assertSecurityHeaders(response, path);
  assert.match(await response.text(), /<h1[ >]/, path);
}
const redirect = await fetch(`${origin}/download`, { redirect: "manual" });
assert.equal(redirect.status, 307);
assert.equal(new URL(redirect.headers.get("location") ?? "", origin).pathname, "/download/");
await redirect.body?.cancel();
const missing = await fetch(`${origin}/this-page-does-not-exist/`);
assert.equal(missing.status, 404);
assert.match(await missing.text(), /Page not found/);
assertSecurityHeaders(missing, "/this-page-does-not-exist/");
for (const path of ["/404", "/404/", "/404.html"]) {
  const explicitNotFound = await fetch(`${origin}${path}`, { redirect: "manual" });
  assert.equal(explicitNotFound.status, 404, path);
  assert.match(await explicitNotFound.text(), /Page not found/, path);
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
  "/assets/arcusis-symbol-green.svg",
  "/assets/arcusis-symbol-white.svg",
  "/assets/arcusis-logo-green.svg",
  "/assets/fonts/ArcusisSans.woff2",
  "/licenses/ArcusisSans-OFL.txt",
  "/assets/geist-mono.woff2",
  "/assets/screens/page-arcusis.webp",
  "/robots.txt",
  "/sitemap.xml",
]) {
  const response = await fetch(`${origin}${path}`);
  assert.equal(response.status, 200, path);
  const data = Buffer.from(await response.arrayBuffer());
  assert.ok(data.length > 0, `Empty asset at ${path}`);
  if (path.endsWith(".webp")) {
    assert.equal(data.toString("ascii", 0, 4), "RIFF", path);
    assert.equal(data.toString("ascii", 8, 12), "WEBP", path);
  }
}
console.log(
  `Wrangler HTTP checks passed: ${paths.length} pages, headers, assets, directory redirect, 404, and appcast boundary.`,
);
