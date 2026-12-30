// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { parseHTML } from "linkedom";
import { HomePage } from "../src/components/home";
import { tourCards, tourFeatures } from "../src/components/tour";
import { Pages } from "../src/pages";
import { initializeTour } from "../src/tour";

test("homepage workbench and craft inspector render distinct screenshots with ARIA tabs", () => {
  const document = parseHTML(HomePage()).document;
  assert.ok(tourFeatures.length >= 7 && tourFeatures.length <= 10);
  assert.equal(
    tourFeatures.some((feature) => feature.id === "stop-loading"),
    false,
  );
  assert.ok(tourCards.some((card) => card.id === "stop-loading"));

  const tablists = [...document.querySelectorAll<HTMLElement>('[role="tablist"]')];
  assert.ok(tablists.length >= 2, "expected workbench and craft inspector tablists");

  const workbenchTabs = [...document.querySelectorAll<HTMLElement>("[data-workbench-tab]")];
  const workbenchPanels = [...document.querySelectorAll<HTMLElement>("[data-workbench-panel]")];
  const craftTabs = [...document.querySelectorAll<HTMLElement>("[data-craft-tab]")];
  const craftPanels = [...document.querySelectorAll<HTMLElement>("[data-craft-panel]")];

  assert.equal(workbenchTabs.length, tourFeatures.length);
  assert.equal(workbenchPanels.length, tourFeatures.length);
  assert.equal(craftTabs.length, tourCards.length);
  assert.equal(craftPanels.length, tourCards.length);

  for (const tab of [...workbenchTabs, ...craftTabs]) {
    assert.equal(tab.getAttribute("role"), "tab");
    assert.ok(tab.getAttribute("aria-controls"));
  }
  for (const panel of [...workbenchPanels, ...craftPanels]) {
    assert.equal(panel.getAttribute("role"), "tabpanel");
    assert.equal(panel.hasAttribute("hidden"), false, "no-JS panels must stay visible");
  }

  const files: string[] = [];
  for (const [nodes, items] of [
    [workbenchPanels, tourFeatures],
    [craftPanels, tourCards],
  ] as const) {
    for (const node of nodes) {
      const item = items.find((entry) => entry.id === node.id);
      assert.ok(item, node.id);
      const shot = node.querySelector("img");
      assert.equal(shot?.getAttribute("src"), `/assets/screens/${item.shot.file}`, node.id);
      assert.equal(shot?.getAttribute("width"), String(Math.round(item.shot.width / 2)), node.id);
      assert.equal(shot?.getAttribute("height"), String(Math.round(item.shot.height / 2)), node.id);
      assert.ok(shot?.getAttribute("alt"));
      files.push(item.shot.file);
    }
  }
  assert.equal(new Set(files).size, files.length, "each panel needs its own screenshot");

  const text = document.documentElement.textContent ?? "";
  assert.equal(text.includes("REFERENCE CAPTURE"), false);
  assert.equal(text.includes("45 bytes"), false);
  assert.equal(text.includes("parity-user"), false);
  assert.equal(text.includes("127.0.0.1"), false);
  assert.equal(text.includes("0.1.0"), false);
  assert.equal(text.includes("0.2.0"), false);
  assert.match(text, /What’s new in Shaar 0\.3\.7/);
  assert.match(text, /Current release 0\.3\.7/);
  assert.match(text, /Shaar 0\.3\.7 · MPL-2\.0/);
  assert.ok(document.querySelector("#extensions .workbench-shot img"));
  assert.ok(document.querySelector("#launcher .workbench-shortcuts kbd"));
  assert.ok(document.querySelector("#extension-consent .craft-shot img"));
  assert.ok(document.querySelector("#stop-loading .craft-shot img"));
});

test("0.3.7 is the current release with no preview block or unverified claims", () => {
  const pages = Pages("", "", "");
  const home = HomePage();
  const changelog = pages.find((page) => page.path === "/changelog/");
  assert.ok(changelog);
  const { document } = parseHTML(changelog.body);
  assert.equal(document.querySelector("#preview"), null);
  const current = document.querySelector("#current");
  assert.ok(current);
  assert.equal(current.querySelector("h2")?.textContent, "0.3.7 Current release");
  assert.match(home, /href="\/changelog\/#current">What’s new in Shaar 0\.3\.7/);
  assert.doesNotMatch(home, /\/changelog\/#preview/);
  assert.doesNotMatch(home, /\bOpus\b/i);
  for (const page of pages) {
    assert.doesNotMatch(page.body, /\/changelog\/#preview/, page.path);
    assert.doesNotMatch(page.body, /\bOpus\b/i, page.path);
    for (const forbidden of [
      "4.6–6×",
      "100% coverage",
      "CoreSpotlight",
      "API mocking",
      "Vitals HUD",
      "Multi-Viewport",
      "Event Scrubber",
      "Live CSS Diff",
      "Storage Cockpit",
    ]) {
      assert.equal(page.body.includes(forbidden), false, `${page.path}: ${forbidden}`);
    }
  }
});

test("download, handbook, and changelog treat 0.3.7 as the current release", () => {
  const pages = Pages("", "", "");
  const download = pages.find((page) => page.path === "/download/");
  const handbook = pages.find((page) => page.path === "/handbook/");
  const changelog = pages.find((page) => page.path === "/changelog/");
  assert.ok(download);
  assert.ok(handbook);
  assert.ok(changelog);
  const releases = "https://github.com/arcusis/shaar/releases";
  assert.ok(download.body.includes(`${releases}/download/v0.3.7/Shaar_0.3.7_aarch64.dmg`));
  assert.ok(download.body.includes(`${releases}/download/v0.3.7/Shaar-0.3.7-macos.zip`));
  assert.ok(changelog.body.includes(`${releases}/tag/v0.3.7`));
  const sums = parseHTML(download.body).document.querySelector("#check-the-file + p + pre");
  assert.match(
    sums?.textContent ?? "",
    /^[0-9a-f]{64} {2}Shaar_0\.3\.7_aarch64\.dmg\n[0-9a-f]{64} {2}Shaar-0\.3\.7-macos\.zip$/,
  );
  assert.match(download.body, /Shaar 0\.3\.7/);
  assert.match(handbook.body, /\/assets\/screens\/spaces\.webp/);
  assert.match(handbook.body, /\/assets\/screens\/command-t\.webp/);
  assert.match(handbook.body, /⌥⇧⌘C/);
  assert.match(handbook.body, /id="protected-video"/);
  const handbookDoc = parseHTML(handbook.body).document;
  for (const image of handbookDoc.querySelectorAll("img")) {
    assert.ok(image.getAttribute("width"), image.getAttribute("src") ?? "handbook img");
    assert.ok(image.getAttribute("height"), image.getAttribute("src") ?? "handbook img");
  }
  const shortcutsScroll = handbookDoc.querySelector(".legal-table-scroll");
  assert.equal(shortcutsScroll?.getAttribute("tabindex"), "0");
  const shortcutsTable = shortcutsScroll?.querySelector("table.handbook-shortcuts");
  assert.ok(shortcutsTable);
  const shortcutHeaders = [...shortcutsTable.querySelectorAll("th")];
  assert.equal(shortcutHeaders.length, 2);
  for (const header of shortcutHeaders) {
    assert.equal(header.getAttribute("scope"), "col");
  }
  assert.equal(download.body.includes("0.1.0"), false);
  assert.equal(download.body.includes("Coming in"), false);
  assert.equal(changelog.body.includes("Coming soon"), false);
  assert.equal(changelog.body.includes("0.1.0"), false);
  assert.match(changelog.body, /Current release/);
});

test("passkey guidance distinguishes Bitwarden prompts from iCloud Keychain support", () => {
  const notice =
    "The Bitwarden extension can open its own passkey prompt. Shaar 0.3.7 does not support passkeys from iCloud Keychain.";
  const home = HomePage();
  assert.match(home, /Bitwarden can open its own passkey prompt/);
  assert.doesNotMatch(home, /Apple Passkeys/i);
  for (const page of Pages("", "", "")) {
    assert.doesNotMatch(page.body, /Apple Passkeys/i);
    if (page.path === "/handbook/" || page.path === "/changelog/") {
      assert.ok(page.body.includes(notice));
    }
  }
});

test("streaming limits appear near the download and in release highlights", () => {
  const notice =
    "Shaar 0.3.7 does not include Google Widevine. Some protected audio and video may not play.";
  assert.doesNotMatch(HomePage(), /Widevine/i);
  for (const page of Pages("", "", "")) {
    const { document } = parseHTML(page.body);
    if (page.path === "/download/") {
      assert.equal(document.querySelector(".download-panel + .callout p")?.textContent, notice);
    } else if (page.path === "/changelog/") {
      const heading = document.querySelector("#current.release-notes h3");
      assert.equal(heading?.textContent, "Highlights in 0.3.7");
      const highlights = heading?.nextElementSibling;
      assert.ok(highlights);
      assert.equal(highlights.localName, "ul");
      assert.ok([...highlights.children].some((item) => item.textContent === notice));
    }
    assert.doesNotMatch(page.body.replace(notice, ""), /Widevine/i);
  }
});

test("workbench and craft inspector support keyboard arrow navigation and hash deep links", () => {
  const dom = parseHTML(HomePage());
  const hashListeners: Array<() => void> = [];
  const fakeLocation = { hash: "#launcher" };
  Object.assign(globalThis, {
    document: dom.document,
    window: {
      location: fakeLocation,
      getComputedStyle: () => ({ flexDirection: "column" }),
      matchMedia: () => ({ matches: true, addEventListener: () => {} }),
      addEventListener: (type: string, listener: () => void) => {
        if (type === "hashchange") hashListeners.push(listener);
      },
    },
  });

  initializeTour();

  const launcherTab = dom.document.querySelector<HTMLButtonElement>("#tab-launcher");
  const launcherPanel = dom.document.querySelector<HTMLElement>("#launcher");
  const spacesPanel = dom.document.querySelector<HTMLElement>("#spaces");
  assert.equal(launcherTab?.getAttribute("aria-selected"), "true");
  assert.equal(launcherPanel?.hidden, false);
  assert.equal(spacesPanel?.hidden, true);

  const dispatchKey = (target: HTMLElement | null, key: string) => {
    const event = Object.assign(
      new dom.window.Event("keydown", { bubbles: true, cancelable: true }),
      {
        key,
      },
    );
    target?.dispatchEvent(event);
  };

  // ArrowRight moves from launcher -> extensions
  const extensionsTab = dom.document.querySelector<HTMLButtonElement>("#tab-extensions");
  const extensionsPanel = dom.document.querySelector<HTMLElement>("#extensions");
  dispatchKey(launcherTab, "ArrowRight");
  assert.equal(extensionsTab?.getAttribute("aria-selected"), "true");
  assert.equal(extensionsPanel?.hidden, false);
  assert.equal(launcherPanel?.hidden, true);

  // Home jumps to first tab (spaces), End jumps to last tab (sleeping-tabs)
  dispatchKey(extensionsTab, "Home");
  assert.equal(spacesPanel?.hidden, false);
  const spacesTab = dom.document.querySelector<HTMLButtonElement>("#tab-spaces");
  dispatchKey(spacesTab, "End");
  assert.equal(dom.document.querySelector<HTMLElement>("#sleeping-tabs")?.hidden, false);

  // The explicit "next" action works without a swipe and wraps at the last tab.
  const nextButton = dom.document.querySelector<HTMLButtonElement>("[data-workbench] .tour-next");
  assert.ok(nextButton);
  nextButton.click();
  assert.equal(spacesTab?.getAttribute("aria-selected"), "true");
  assert.equal(spacesPanel?.hidden, false);

  // Hash change selects a craft inspector panel
  fakeLocation.hash = "#stop-loading";
  for (const listener of hashListeners) listener();
  assert.equal(dom.document.querySelector<HTMLElement>("#stop-loading")?.hidden, false);
  assert.equal(dom.document.querySelector<HTMLElement>("#extension-consent")?.hidden, true);
});

test("same-hash Features links reselect workbench tab and reveal it inside horizontal rail", () => {
  const dom = parseHTML(HomePage());
  const fakeLocation = new URL("https://shaar.test/#spaces");
  const hashListeners: Array<() => void> = [];
  const resizeListeners: Array<() => void> = [];
  let flexDirection = "row";
  Object.assign(globalThis, {
    document: dom.document,
    window: {
      location: fakeLocation,
      getComputedStyle: () => ({ flexDirection }),
      matchMedia: () => ({ matches: true }),
      addEventListener: (type: string, listener: () => void) => {
        if (type === "hashchange") hashListeners.push(listener);
        if (type === "resize") resizeListeners.push(listener);
      },
    },
  });

  const rail = dom.document.querySelector<HTMLElement>(".workbench-tabs");
  const spacesTab = dom.document.querySelector<HTMLButtonElement>("#tab-spaces");
  const launcherTab = dom.document.querySelector<HTMLButtonElement>("#tab-launcher");
  const root = dom.document.querySelector<HTMLElement>("[data-workbench]");
  const rootScrolls: Array<boolean | ScrollIntoViewOptions | undefined> = [];
  if (root) {
    root.scrollIntoView = (options?: boolean | ScrollIntoViewOptions) => {
      rootScrolls.push(options);
    };
  }
  Object.defineProperties(rail, {
    clientWidth: { value: 120, configurable: true },
    scrollLeft: { value: 0, writable: true, configurable: true },
  });
  Object.defineProperties(spacesTab, {
    offsetLeft: { value: 240, configurable: true },
    offsetWidth: { value: 80, configurable: true },
  });

  initializeTour();
  assert.equal(spacesTab?.getAttribute("aria-selected"), "true");
  assert.equal(rail?.getAttribute("aria-orientation"), "horizontal");
  assert.equal(rail?.scrollLeft, 200, "startup reveals active tab within rail");
  assert.deepEqual(
    rootScrolls,
    [{ behavior: "instant", block: "start" }],
    "startup with matching hash scrolls tab group into view immediately",
  );

  flexDirection = "column";
  for (const listener of resizeListeners) listener();
  assert.equal(rail?.getAttribute("aria-orientation"), "vertical");

  launcherTab?.click();
  assert.equal(launcherTab?.getAttribute("aria-selected"), "true");
  const link = dom.document.querySelector<HTMLAnchorElement>('a[href="/#spaces"]');
  assert.ok(link, "expected rendered Features navigation link");
  link.click();
  assert.equal(spacesTab?.getAttribute("aria-selected"), "true");
  assert.equal(dom.document.querySelector<HTMLElement>("#spaces")?.hidden, false);
  assert.equal(rootScrolls.length, 1, "same-hash link must not trigger extra jump");
});

test("startup without a matching hash does not scroll tour sections", () => {
  const dom = parseHTML(HomePage());
  Object.assign(globalThis, {
    document: dom.document,
    window: {
      location: new URL("https://shaar.test/"),
      getComputedStyle: () => ({ flexDirection: "column" }),
      matchMedia: () => ({ matches: false }),
      addEventListener: () => {},
    },
  });
  let scrollCalls = 0;
  for (const root of dom.document.querySelectorAll<HTMLElement>(
    "[data-workbench], [data-craft-inspector]",
  )) {
    root.scrollIntoView = () => {
      scrollCalls += 1;
    };
  }

  initializeTour();
  assert.equal(scrollCalls, 0);
});

test("workbench and craft inspector stay readable without JavaScript and preserve aspect ratios", () => {
  const document = parseHTML(HomePage()).document;
  assert.ok(document.querySelector("#spaces h3"));
  assert.ok(document.querySelector("#hebrew img"));
  assert.ok(document.querySelector("#downloads img"));
  const styles = readFileSync(new URL("../src/styles.css", import.meta.url), "utf8");
  assert.match(styles, /@media \(prefers-reduced-motion: reduce\)/);
  assert.match(styles, /\.workbench-shot img\s*\{[^}]*object-fit:\s*contain/);
  assert.match(styles, /\.craft-shot img\s*\{[^}]*object-fit:\s*contain/);
});

test("the Mac App Store status shows as text, never as Apple's badge, until the app is live", () => {
  const label = "Coming soon to the Mac App Store";
  assert.match(HomePage(), new RegExp(`class="appstore-soon"[^>]*>.*${label}`));
  const download = Pages("", "", "").find((page) => page.path === "/download/");
  assert.ok(download?.body.includes(label));
  for (const page of [HomePage(), download?.body ?? ""]) {
    assert.doesNotMatch(page, /apps\.apple\.com|Download_on_the|app-store-badge/i);
  }
});
