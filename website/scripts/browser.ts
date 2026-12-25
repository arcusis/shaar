// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Start and stop a headless browser for the site checks.

import { type ChildProcess, spawn } from "node:child_process";
import { closeSync, existsSync, mkdtempSync, openSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";

// A hosted runner can need about 10 seconds for a start: a limit of 10 seconds stopped 5 of 162
// checks (15 to 23 December 2026).
const startLimitMs = 30_000;
const outputLimit = 4_000;

export type RunningBrowser = { process: ChildProcess; profile: string; port: number };
type LaunchedBrowser = Omit<RunningBrowser, "port">;

const outputFile = (profile: string) => join(profile, "browser-output.log");

function launch(executable: string): LaunchedBrowser {
  const profile = mkdtempSync(join(tmpdir(), "shaar-a11y-"));
  const output = openSync(outputFile(profile), "w");
  const process = spawn(
    executable,
    [
      "--headless=new",
      "--remote-debugging-port=0",
      `--user-data-dir=${profile}`,
      "--no-first-run",
      "--no-default-browser-check",
      "--enable-logging=stderr",
      "about:blank",
    ],
    { stdio: ["ignore", output, output], detached: true },
  );
  closeSync(output);
  return { process, profile };
}

// A browser that a signal has ended has no exit code.
function hasEnded({ process }: LaunchedBrowser): boolean {
  return process.exitCode !== null || process.signalCode !== null;
}

// The file can be there for a moment before the port is in it.
function readPort(profile: string): number {
  const file = join(profile, "DevToolsActivePort");
  return existsSync(file) ? Number(readFileSync(file, "utf8").split("\n")[0]) : 0;
}

async function waitForPort(browser: LaunchedBrowser, limitMs: number): Promise<number> {
  const deadline = Date.now() + limitMs;
  while (Date.now() < deadline && !hasEnded(browser)) {
    const port = readPort(browser.profile);
    if (port) return port;
    await delay(100);
  }
  return 0;
}

function describeFailedStart(browser: LaunchedBrowser, ended: boolean, limitMs: number): string {
  const { exitCode, signalCode } = browser.process;
  const reason = ended
    ? `The browser ended before it was ready (${signalCode ?? `exit code ${exitCode}`}).`
    : `The browser runs, but gave no debugging port in ${limitMs / 1000} seconds.`;
  const output = readFileSync(outputFile(browser.profile), "utf8").trim().slice(-outputLimit);
  return `${reason} Its own output:\n${output || "(none)"}`;
}

/** Starts a browser without a window. One that ends before it is ready is started once more. */
export async function startBrowser(
  executable: string,
  { limitMs = startLimitMs, startsLeft = 2 } = {},
): Promise<RunningBrowser> {
  const started = Date.now();
  const browser = launch(executable);
  const port = await waitForPort(browser, limitMs);
  if (port) {
    console.error(`The browser was ready after ${((Date.now() - started) / 1000).toFixed(1)} s.`);
    return { ...browser, port };
  }
  const ended = hasEnded(browser);
  const problem = describeFailedStart(browser, ended, limitMs);
  await stopBrowser(browser);
  if (!ended || startsLeft === 1) throw new Error(problem);
  console.error(`${problem}\nStarting the browser once more.`);
  return startBrowser(executable, { limitMs, startsLeft: startsLeft - 1 });
}

// Whether the group is still there. macOS answers EPERM, not ESRCH, for a group that has ended while
// Node has not collected its processes yet.
function signalGroup({ process: browser }: LaunchedBrowser, signal: NodeJS.Signals | 0): boolean {
  if (!browser.pid) return false;
  try {
    // Negative pid targets the process group, which holds Chrome's helper processes.
    process.kill(-browser.pid, signal);
    return true;
  } catch (error) {
    return (error as NodeJS.ErrnoException).code !== "ESRCH";
  }
}

async function waitForGroupExit(browser: LaunchedBrowser, timeoutMs: number) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (!signalGroup(browser, 0)) return true;
    await delay(100);
  }
  return false;
}

// A leftover temp directory must not fail a run whose accessibility result is clean.
function removeProfile(profile: string) {
  try {
    rmSync(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 250 });
  } catch (error) {
    console.warn(`Could not remove the temporary browser profile ${profile}: ${error}`);
  }
}

// Chrome's helper processes keep writing to the profile after the main process exits,
// so stop the whole group and wait for it before the profile is deleted.
export async function stopBrowser(browser: LaunchedBrowser) {
  signalGroup(browser, "SIGTERM");
  if (!(await waitForGroupExit(browser, 5_000))) {
    signalGroup(browser, "SIGKILL");
    await waitForGroupExit(browser, 5_000);
  }
  removeProfile(browser.profile);
}
