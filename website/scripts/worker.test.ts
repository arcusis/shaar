// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import worker from "../src/worker";

const assetHeaders = {
  "Content-Type": "text/html; charset=utf-8",
  "Content-Security-Policy": "default-src 'self'; script-src 'self'; frame-ancestors 'none'",
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "strict-origin-when-cross-origin",
  "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
  "X-Frame-Options": "DENY",
  "Strict-Transport-Security": "max-age=31536000; includeSubDomains",
  "Cache-Control": "public, max-age=0, must-revalidate, no-transform",
};

test("explicit 404 paths return status 404 while preserving ASSETS headers", async () => {
  for (const path of ["/404", "/404/", "/404.html"]) {
    const requestedPaths: string[] = [];
    const response = await worker.fetch(new Request(`https://shaar.arcusis.com${path}`), {
      ASSETS: {
        async fetch(request: Request) {
          requestedPaths.push(new URL(request.url).pathname);
          return new Response("<h1>Page not found</h1>", {
            status: 200,
            headers: assetHeaders,
          });
        },
      },
    });

    assert.deepEqual(requestedPaths, ["/404"], path);
    assert.equal(response.status, 404, path);
    assert.equal(response.statusText, "Not Found", path);
    assert.equal(await response.text(), "<h1>Page not found</h1>", path);
    for (const [name, value] of Object.entries(assetHeaders)) {
      assert.equal(response.headers.get(name), value, `${path}: ${name}`);
    }
  }
});

test("explicit 404 handling does not inject duplicate headers absent from ASSETS", async () => {
  const response = await worker.fetch(new Request("https://shaar.arcusis.com/404.html"), {
    ASSETS: {
      async fetch() {
        return new Response("not found", {
          status: 200,
          headers: { "Content-Type": "text/html; charset=utf-8" },
        });
      },
    },
  });

  assert.equal(response.status, 404);
  assert.equal(response.headers.get("X-Frame-Options"), null);
  assert.equal(response.headers.get("Strict-Transport-Security"), null);
  assert.equal(response.headers.get("Cache-Control"), null);
});

test("other paths pass straight through to ASSETS without altering Cache-Control", async () => {
  for (const path of ["/", "/assets/shaar.webp", "/assets/fonts/ArcusisSans.woff2"]) {
    const assetResponse = new Response("asset-bytes", {
      status: 200,
      headers: {
        "Cache-Control": "public, max-age=0, must-revalidate",
        "X-Frame-Options": "DENY",
      },
    });
    let forwardedPath = "";
    const response = await worker.fetch(new Request(`https://shaar.arcusis.com${path}`), {
      ASSETS: {
        async fetch(request: Request) {
          forwardedPath = new URL(request.url).pathname;
          return assetResponse;
        },
      },
    });

    assert.equal(forwardedPath, path);
    assert.equal(response, assetResponse);
    assert.equal(response.headers.get("Cache-Control"), "public, max-age=0, must-revalidate");
  }
});
