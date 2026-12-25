// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Drive a local page of the site through the browser's DevTools protocol.

import { existsSync } from "node:fs";
import { startBrowser, stopBrowser } from "./browser";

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

/** The checks load pages from a preview on this computer only. */
export function localTarget(url: string): URL {
  const target = new URL(url);
  if (!localOrigin.test(target.origin)) {
    throw new Error(`Browser checks require a local preview URL, not ${url}`);
  }
  return target;
}

type PageTarget = { type: string; webSocketDebuggerUrl: string };

async function pageSocketUrl(port: number): Promise<string> {
  const response = await fetch(`http://127.0.0.1:${port}/json/list`);
  const targets = (await response.json()) as PageTarget[];
  const page = targets.find((target) => target.type === "page");
  if (!page) throw new Error("The browser has no page target.");
  return page.webSocketDebuggerUrl;
}

export class DevToolsSession {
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
    })) as {
      result: { value: string };
      exceptionDetails?: { text: string; exception?: { description?: string } };
    };
    const problem = result.exceptionDetails;
    if (problem) throw new Error(problem.exception?.description ?? problem.text);
    return result.result.value;
  }

  /** Opens a page and waits until it is loaded. */
  async open(url: string): Promise<void> {
    await this.send("Page.enable");
    const loaded = this.waitForEvent("Page.loadEventFired", 30_000);
    const { errorText } = await this.send("Page.navigate", { url });
    if (errorText) throw new Error(`The browser could not open ${url}: ${errorText}`);
    await loaded;
  }

  close() {
    this.socket.close();
  }
}

/** Runs a check in a browser without a window and stops the browser after it. */
export async function withBrowserPage<T>(check: (page: DevToolsSession) => Promise<T>): Promise<T> {
  const browser = await startBrowser(resolveBrowser());
  try {
    const page = await DevToolsSession.connect(await pageSocketUrl(browser.port));
    const result = await check(page);
    page.close();
    return result;
  } finally {
    await stopBrowser(browser);
  }
}
