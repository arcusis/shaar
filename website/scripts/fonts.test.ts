// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fetchFontAsset, fontPins, parseFaces, prepareFonts } from "./fonts";

const fixtureFont = readFileSync(
  new URL(
    "../node_modules/@fontsource-variable/geist-mono/files/geist-mono-latin-wght-normal.woff2",
    import.meta.url,
  ),
);
const fixturePins = {
  "cabinet-grotesk.woff2": sha256(fixtureFont),
  "switzer.woff2": sha256(fixtureFont),
};

function sha256(data: Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

test("font CSS ignores inherited family names", () => {
  assert.deepEqual(
    parseFaces(
      "@font-face{font-family:'toString';src:url('https://fonts.test/font.woff2');font-weight:300 900;font-style:normal;}",
    ),
    [],
  );
});

test("font requests abort after their configured timeout", async () => {
  const originalFetch = globalThis.fetch;
  // AbortSignal.timeout uses an unrefed timer; the mocked fetch has no socket to keep Node alive.
  const keepAlive = setTimeout(() => {}, 100);
  globalThis.fetch = (_input, init) =>
    new Promise((_resolve, reject) => {
      const signal = init?.signal;
      if (!signal) {
        reject(new Error("Missing request timeout signal"));
        return;
      }
      signal.addEventListener("abort", () => reject(signal.reason), { once: true });
    });
  try {
    await assert.rejects(fetchFontAsset("https://fonts.test/font.woff2", 5), {
      name: "TimeoutError",
    });
  } finally {
    clearTimeout(keepAlive);
    globalThis.fetch = originalFetch;
  }
});

function fontshareFetch(body: string | Uint8Array): typeof fetch {
  return async (input) => {
    const url = String(input);
    if (!url.includes("api.fontshare.com"))
      return new Response(typeof body === "string" ? body : new Uint8Array(body).buffer);
    const family = url.includes("cabinet-grotesk") ? "Cabinet Grotesk" : "Switzer";
    const file = url.includes("cabinet-grotesk") ? "cabinet-grotesk" : "switzer";
    return new Response(
      `@font-face{font-family:'${family}';src:url('https://fonts.test/${file}.woff2');font-weight:300 900;font-style:normal;}`,
    );
  };
}

interface FontFixture {
  cache: string;
  output: string;
}

/** Runs `body` in a temp cache/output pair with `fetch` replaced, restoring both afterwards. */
async function withFontFixture(
  mockFetch: typeof fetch,
  body: (fixture: FontFixture) => Promise<void>,
): Promise<void> {
  const root = mkdtempSync(join(tmpdir(), "shaar-fonts-"));
  const originalFetch = globalThis.fetch;
  globalThis.fetch = mockFetch;
  try {
    await body({ cache: join(root, "cache"), output: join(root, "output") });
  } finally {
    globalThis.fetch = originalFetch;
    rmSync(root, { recursive: true, force: true });
  }
}

function writeCachedManifest(cache: string, manifest: unknown): void {
  mkdirSync(cache, { recursive: true });
  writeFileSync(join(cache, "fonts.json"), JSON.stringify(manifest));
}

const switzerFace = { family: "Switzer", file: "switzer.woff2", weight: "300 900" };
const cabinetFace = { family: "Cabinet Grotesk", file: "cabinet-grotesk.woff2", weight: "300 900" };

test("CSS and font downloads all use timeout signals", async () => {
  const signals: (AbortSignal | null | undefined)[] = [];
  const mock = fontshareFetch(fixtureFont);
  await withFontFixture(
    async (input, init) => {
      signals.push(init?.signal);
      return mock(input, init);
    },
    async ({ cache, output }) => {
      assert.equal((await prepareFonts(cache, output, fixturePins)).length, 2);
      assert.equal(signals.length, 4);
      assert.ok(signals.every((signal) => signal instanceof AbortSignal));
    },
  );
});

test("font CSS only accepts HTTPS asset URLs", () => {
  const css = (url: string) =>
    `@font-face{font-family:'Switzer';src:url('${url}');font-weight:300 900;font-style:normal;}`;
  assert.deepEqual(parseFaces(css("http://fonts.test/font.woff2")), []);
  assert.equal(parseFaces(css("//fonts.test/font.woff2"))[0]?.url, "https://fonts.test/font.woff2");
});

test("pinned hashes cover every site font file", () => {
  assert.deepEqual(Object.keys(fontPins).sort(), ["cabinet-grotesk.woff2", "switzer.woff2"]);
  for (const hash of Object.values(fontPins)) assert.match(hash, /^[0-9a-f]{64}$/);
});

test("valid WOFF2 assets matching their pins are cached and copied", async () => {
  await withFontFixture(fontshareFetch(fixtureFont), async ({ cache, output }) => {
    const faces = await prepareFonts(cache, output, fixturePins);
    assert.equal(faces.length, 2);
    assert.deepEqual(readFileSync(join(output, "cabinet-grotesk.woff2")), fixtureFont);
    assert.deepEqual(readFileSync(join(output, "switzer.woff2")), fixtureFont);
    assert.ok(existsSync(join(cache, "fonts.json")));
  });
});

test("a downloaded font that differs from its pin fails the build without caching it", async () => {
  const changedPins = { ...fixturePins, "switzer.woff2": "0".repeat(64) };
  await withFontFixture(fontshareFetch(fixtureFont), async ({ cache, output }) => {
    await assert.rejects(prepareFonts(cache, output, changedPins), /switzer\.woff2 changed/);
    assert.equal(existsSync(join(cache, "fonts.json")), false);
    assert.equal(existsSync(join(output, "switzer.woff2")), false);
  });
});

test("a font without a pinned hash fails the build", async () => {
  await withFontFixture(fontshareFetch(fixtureFont), async ({ cache, output }) => {
    await assert.rejects(
      prepareFonts(cache, output, {
        "cabinet-grotesk.woff2": fixturePins["cabinet-grotesk.woff2"],
      }),
      /No pinned SHA-256 for switzer\.woff2/,
    );
  });
});

test("a failed Fontshare request fails the build", async () => {
  await withFontFixture(
    async () => new Response("down", { status: 503 }),
    async ({ cache, output }) => {
      await assert.rejects(prepareFonts(cache, output, fixturePins), /Fontshare CSS returned 503/);
    },
  );
});

test("a failed font download fails the build", async () => {
  const mock = fontshareFetch(fixtureFont);
  await withFontFixture(
    async (input, init) =>
      String(input).includes("fonts.test")
        ? new Response("gone", { status: 404 })
        : mock(input, init),
    async ({ cache, output }) => {
      await assert.rejects(prepareFonts(cache, output, fixturePins), /Font download returned 404/);
    },
  );
});

test("a successful non-WOFF2 response fails the build without caching it", async () => {
  await withFontFixture(
    fontshareFetch("<!doctype html><title>Unavailable</title>"),
    async ({ cache, output }) => {
      await assert.rejects(prepareFonts(cache, output, fixturePins), /not WOFF2/);
      assert.equal(existsSync(join(cache, "fonts.json")), false);
      assert.equal(existsSync(join(output, "switzer.woff2")), false);
      assert.equal(existsSync(join(output, "cabinet-grotesk.woff2")), false);
    },
  );
});

test("a WOFF2 signature with an empty header fails the build without caching it", async () => {
  const malformed = new Uint8Array(48);
  malformed.set(Buffer.from("wOF2"));
  new DataView(malformed.buffer).setUint32(8, malformed.byteLength);
  await withFontFixture(fontshareFetch(malformed), async ({ cache, output }) => {
    await assert.rejects(prepareFonts(cache, output, fixturePins), /not WOFF2/);
    assert.equal(existsSync(join(cache, "fonts.json")), false);
  });
});

test("unparseable font CSS fails the build without caching an empty manifest", async () => {
  await withFontFixture(
    async () => new Response("<!doctype html><title>Unavailable</title>"),
    async ({ cache, output }) => {
      await assert.rejects(prepareFonts(cache, output, fixturePins), /did not include all/);
      assert.equal(existsSync(join(cache, "fonts.json")), false);
    },
  );
});

test("incomplete font CSS fails the build without caching a partial manifest", async () => {
  await withFontFixture(
    async (input) =>
      String(input).includes("cabinet-grotesk")
        ? new Response(
            "@font-face{font-family:'Cabinet Grotesk';src:url('https://fonts.test/cabinet.woff2');font-weight:300 900;font-style:normal;}",
          )
        : new Response("<!doctype html><title>Unavailable</title>"),
    async ({ cache, output }) => {
      await assert.rejects(prepareFonts(cache, output, fixturePins), /did not include all/);
      assert.equal(existsSync(join(cache, "fonts.json")), false);
    },
  );
});

test("a valid cache is used without any network request", async () => {
  await withFontFixture(
    async () => {
      throw new Error("unexpected network request");
    },
    async ({ cache, output }) => {
      writeCachedManifest(cache, [cabinetFace, switzerFace]);
      writeFileSync(join(cache, "cabinet-grotesk.woff2"), fixtureFont);
      writeFileSync(join(cache, "switzer.woff2"), fixtureFont);
      assert.equal((await prepareFonts(cache, output, fixturePins)).length, 2);
      assert.deepEqual(readFileSync(join(output, "switzer.woff2")), fixtureFont);
    },
  );
});

test("a changed cached font is discarded and downloaded again", async () => {
  await withFontFixture(fontshareFetch(fixtureFont), async ({ cache, output }) => {
    writeCachedManifest(cache, [cabinetFace, switzerFace]);
    writeFileSync(join(cache, "cabinet-grotesk.woff2"), fixtureFont);
    writeFileSync(join(cache, "switzer.woff2"), Buffer.concat([fixtureFont, Buffer.from("x")]));
    await prepareFonts(cache, output, fixturePins);
    assert.deepEqual(readFileSync(join(output, "switzer.woff2")), fixtureFont);
    assert.deepEqual(readFileSync(join(cache, "switzer.woff2")), fixtureFont);
  });
});

test("a changed cached font fails the build when the download is not pinned either", async () => {
  await withFontFixture(fontshareFetch("<!doctype html>"), async ({ cache, output }) => {
    writeCachedManifest(cache, [cabinetFace, switzerFace]);
    writeFileSync(join(cache, "cabinet-grotesk.woff2"), "<!doctype html>");
    writeFileSync(join(cache, "switzer.woff2"), "<!doctype html>");
    await assert.rejects(prepareFonts(cache, output, fixturePins), /not WOFF2/);
    assert.equal(existsSync(join(output, "switzer.woff2")), false);
  });
});

test("invalid cached manifests are discarded and downloaded again", async () => {
  const invalid: [string, unknown][] = [
    ["empty", []],
    ["unexpected font path", [{ ...switzerFace, file: "../outside.woff2" }]],
    ["inherited family name", [{ family: "toString", file: "toString.woff2", weight: "300 900" }]],
    ["missing font file", [switzerFace]],
  ];
  for (const [name, manifest] of invalid) {
    await withFontFixture(fontshareFetch(fixtureFont), async ({ cache, output }) => {
      writeCachedManifest(cache, manifest);
      const faces = await prepareFonts(cache, output, fixturePins);
      assert.equal(faces.length, 2, name);
      assert.deepEqual(readFileSync(join(output, "switzer.woff2")), fixtureFont, name);
    });
  }
});

test("a cached manifest that is not JSON is discarded and downloaded again", async () => {
  await withFontFixture(fontshareFetch(fixtureFont), async ({ cache, output }) => {
    mkdirSync(cache, { recursive: true });
    writeFileSync(join(cache, "fonts.json"), "not JSON");
    assert.equal((await prepareFonts(cache, output, fixturePins)).length, 2);
  });
});
