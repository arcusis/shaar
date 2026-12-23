// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { existsSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { accessibilityStandards } from "../src/a11y";
import { startBrowser, stopBrowser } from "./browser";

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
  const { errorText } = await session.send("Page.navigate", { url });
  if (errorText) throw new Error(`The browser could not open ${url}: ${errorText}`);
  await loaded;
  await session.evaluate(`${axe}\n'axe ready'`);
  return JSON.parse(await session.evaluate(axeRunExpression()));
}

async function main() {
  const url = resolveTarget();
  const browser = await startBrowser(resolveBrowser());
  try {
    const session = await DevToolsSession.connect(await pageSocketUrl(browser.port));
    const report = await runAxe(session, url);
    session.close();
    console.log(JSON.stringify(report, null, 2));
    if (!report.passes) throw new Error("The accessibility check found nothing to check.");
    if (report.violations.length) process.exitCode = 1;
  } finally {
    await stopBrowser(browser);
  }
}

await main();
