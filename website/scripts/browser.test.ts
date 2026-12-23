// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { type TestContext, test } from "node:test";
import { startBrowser, stopBrowser } from "./browser";

const writePort = 'echo 4321 > "$profile/DevToolsActivePort"';
const stayOpen = "exec sleep 60";

/** A shell script in place of the browser. It notes the profile of each start. */
function standIn(t: TestContext, ...lines: string[]) {
  const directory = mkdtempSync(join(tmpdir(), "shaar-browser-test-"));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const executable = join(directory, "browser");
  const starts = join(directory, "starts");
  const script = [
    "#!/bin/sh",
    'for argument; do case "$argument" in --user-data-dir=*) profile=$(echo "$argument" | cut -d= -f2-);; esac; done',
    `echo "$profile" >> "${starts}"`,
    `start=$(grep -c . "${starts}")`,
    ...lines,
  ];
  writeFileSync(executable, script.join("\n"), { mode: 0o755 });
  return {
    executable,
    profiles: () => readFileSync(starts, "utf8").trim().split("\n"),
  };
}

test("a slow browser is waited for and stopped with its profile", async (t) => {
  const { executable, profiles } = standIn(t, "sleep 0.5", writePort, stayOpen);
  const browser = await startBrowser(executable);
  assert.equal(browser.port, 4321);
  await stopBrowser(browser);
  assert.throws(() => process.kill(Number(browser.process.pid), 0), { code: "ESRCH" });
  assert.deepEqual(profiles().map(existsSync), [false]);
});

test("a port file without a port yet is read again", async (t) => {
  const early = ': > "$profile/DevToolsActivePort"';
  const { executable } = standIn(t, early, "sleep 0.5", writePort, stayOpen);
  const browser = await startBrowser(executable);
  await stopBrowser(browser);
  assert.equal(browser.port, 4321);
});

for (const [name, end] of [
  ["an exit code", "exit 3"],
  ["a signal", "kill -KILL $$"],
]) {
  test(`a browser that ends with ${name} is started once more with a new profile`, async (t) => {
    const { executable, profiles } = standIn(t, `[ "$start" = 1 ] && ${end}`, writePort, stayOpen);
    const browser = await startBrowser(executable);
    await stopBrowser(browser);
    assert.equal(browser.port, 4321);
    assert.equal(new Set(profiles()).size, 2);
  });
}

test("a browser that ends twice fails with its own output", async (t) => {
  const { executable, profiles } = standIn(t, 'echo "no usable sandbox" >&2', "exit 3");
  await assert.rejects(startBrowser(executable), /exit code 3[\s\S]*no usable sandbox/);
  assert.equal(profiles().length, 2);
  assert.deepEqual(profiles().map(existsSync), [false, false]);
});

test("a browser that hangs fails with its own output and is not started again", async (t) => {
  const { executable, profiles } = standIn(t, 'echo "waiting for the disk" >&2', stayOpen);
  await assert.rejects(
    startBrowser(executable, { limitMs: 1_000 }),
    /no debugging port in 1 seconds[\s\S]*waiting for the disk/,
  );
  assert.deepEqual(profiles().map(existsSync), [false]);
});
