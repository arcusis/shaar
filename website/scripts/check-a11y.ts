// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { type ChildProcess, spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { accessibilityStandards } from "../src/a11y";

const defaultUrl = "http://localhost:8787/";
const localOrigin = /^http:\/\/(localhost|127\.0\.0\.1):\d+$/;
const browserCandidates = [
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  "/Applications/Chromium.app/Contents/MacOS/Chromium",
  "/usr/bin/google-chrome",
  "/usr/bin/chromium",
  "/usr/bin/chromium-browser",
];

function resolveBrowser(): string {
  const configured = process.env.CHROME_PATH;
  if (configured) return configured;
  const found = browserCandidates.find((path) => existsSync(path));
  if (!found) {
    throw new Error(
      "No Chrome or Chromium found. Install one or set CHROME_PATH to its executable.",
    );
  }
  return found;
}

function resolveTarget(): string {
  const target = new URL(process.argv[2] ?? defaultUrl);
  if (!localOrigin.test(target.origin)) {
    throw new Error(`Accessibility checks require a local preview URL such as ${defaultUrl}`);
  }
  return target.href;
}

async function readDebuggingPort(profile: string, browser: ChildProcess): Promise<number> {
  const file = join(profile, "DevToolsActivePort");
  for (let attempt = 0; attempt < 100; attempt += 1) {
    if (browser.exitCode !== null) throw new Error("The browser exited before it was ready.");
    if (existsSync(file)) return Number(readFileSync(file, "utf8").split("\n")[0]);
    await delay(100);
  }
  throw new Error("Timed out waiting for the browser debugging port.");
}

type PageTarget = { type: string; webSocketDebuggerUrl: string };

async function pageSocketUrl(port: number): Promise<string> {
  const response = await fetch(`http://127.0.0.1:${port}/json/list`);
  const targets = (await response.json()) as PageTarget[];
  const page = targets.find((target) => target.type === "page");
  if (!page) throw new Error("The browser has no page target.");
  return page.webSocketDebuggerUrl;
}

class DevToolsSession {
  private nextId = 1;
  private readonly pending = new Map<number, (message: Record<string, unknown>) => void>();
  private readonly waiters = new Map<string, () => void>();

  private constructor(private readonly socket: WebSocket) {
    socket.addEventListener("message", (event) => this.receive(JSON.parse(String(event.data))));
  }

  static async connect(url: string): Promise<DevToolsSession> {
    const socket = new WebSocket(url);
    await new Promise<void>((resolve, reject) => {
      socket.addEventListener("open", () => resolve(), { once: true });
      socket.addEventListener("error", () => reject(new Error("DevTools connection failed.")), {
        once: true,
      });
    });
    return new DevToolsSession(socket);
  }

  private receive(message: Record<string, unknown>) {
    if (typeof message.id === "number") this.pending.get(message.id)?.(message);
    if (typeof message.method === "string") this.waiters.get(message.method)?.();
  }

  send(method: string, params: Record<string, unknown> = {}): Promise<Record<string, unknown>> {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, (message) => {
        this.pending.delete(id);
        if (message.error) reject(new Error(JSON.stringify(message.error)));
        else resolve(message.result as Record<string, unknown>);
      });
      this.socket.send(JSON.stringify({ id, method, params }));
    });
  }

  waitForEvent(method: string, timeoutMs: number): Promise<void> {
    return new Promise((resolve, reject) => {
      const timer = setTimeout(
        () => reject(new Error(`Timed out waiting for ${method}.`)),
        timeoutMs,
      );
      this.waiters.set(method, () => {
        clearTimeout(timer);
        this.waiters.delete(method);
        resolve();
      });
    });
  }

  async evaluate(expression: string): Promise<string> {
    const result = (await this.send("Runtime.evaluate", {
      expression,
      awaitPromise: true,
      returnByValue: true,
    })) as { result: { value: string }; exceptionDetails?: { text: string } };
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.text);
    return result.result.value;
  }

  close() {
    this.socket.close();
  }
}

// Evaluated in the page through DevTools. Nothing is added to the shipped assets.
function axeRunExpression(): string {
  const standards = JSON.stringify(accessibilityStandards);
  return `axe.run(document, {runOnly: {type: 'tag', values: ${standards}}}).then(result => JSON.stringify({
  url: location.href, passes: result.passes.length,
  violations: result.violations.map(violation => ({id: violation.id, impact: violation.impact, nodes: violation.nodes.map(node => ({target: node.target, summary: node.failureSummary}))})),
  incomplete: result.incomplete.map(check => check.id)
}))`;
}

async function runAxe(session: DevToolsSession, url: string) {
  const require = createRequire(import.meta.url);
  const axe = readFileSync(require.resolve("axe-core/axe.min.js"), "utf8");
  await session.send("Page.enable");
  const loaded = session.waitForEvent("Page.loadEventFired", 30_000);
  await session.send("Page.navigate", { url });
  await loaded;
  await session.evaluate(`${axe}\n'axe ready'`);
  return JSON.parse(await session.evaluate(axeRunExpression()));
}

function signalBrowserGroup(browser: ChildProcess, signal: NodeJS.Signals | 0): boolean {
  if (!browser.pid) return false;
  try {
    // Negative pid targets the process group, which holds Chrome's helper processes.
    process.kill(-browser.pid, signal);
    return true;
  } catch {
    return false;
  }
}

async function waitForBrowserGroupExit(browser: ChildProcess, timeoutMs: number) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (!signalBrowserGroup(browser, 0)) return true;
    await delay(100);
  }
  return false;
}

// Chrome's helper processes keep writing to the profile after the main process exits,
// so stop the whole group and wait for it before the profile is deleted.
async function stopBrowser(browser: ChildProcess) {
  signalBrowserGroup(browser, "SIGTERM");
  if (await waitForBrowserGroupExit(browser, 5_000)) return;
  signalBrowserGroup(browser, "SIGKILL");
  await waitForBrowserGroupExit(browser, 5_000);
}

// A leftover temp directory must not fail a run whose accessibility result is clean.
function removeProfile(profile: string) {
  try {
    rmSync(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 250 });
  } catch (error) {
    console.warn(`Could not remove the temporary browser profile ${profile}: ${error}`);
  }
}

async function main() {
  const url = resolveTarget();
  const profile = mkdtempSync(join(tmpdir(), "shaar-a11y-"));
  const browser = spawn(
    resolveBrowser(),
    [
      "--headless=new",
      "--remote-debugging-port=0",
      `--user-data-dir=${profile}`,
      "--no-first-run",
      "--no-default-browser-check",
      "about:blank",
    ],
    { stdio: "ignore", detached: true },
  );
  try {
    const port = await readDebuggingPort(profile, browser);
    const session = await DevToolsSession.connect(await pageSocketUrl(port));
    const report = await runAxe(session, url);
    session.close();
    console.log(JSON.stringify(report, null, 2));
    if (report.violations.length) process.exitCode = 1;
  } finally {
    await stopBrowser(browser);
    removeProfile(profile);
  }
}

await main();
