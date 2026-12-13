// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { ShaarDemo } from "../src/components/demo";
import { initializeDemo } from "../src/demo";

test("opening address search clears the closed Site controls state", () => {
  const dom = parseHTML(ShaarDemo());
  Object.assign(globalThis, {
    document: dom.document,
    Element: dom.Element,
    HTMLElement: dom.HTMLElement,
    HTMLButtonElement: dom.HTMLButtonElement,
    HTMLImageElement: dom.HTMLImageElement,
    HTMLInputElement: dom.HTMLInputElement,
  });
  const controlsButton = dom.document.querySelector<HTMLButtonElement>("[data-controls]");
  const addressButton = dom.document.querySelector<HTMLButtonElement>(".demo-address");
  const popover = dom.document.querySelector<HTMLElement>(".demo-popover");
  const launcher = dom.document.querySelector<HTMLElement>(".demo-launcher");
  assert.ok(controlsButton);
  assert.ok(addressButton);
  assert.ok(popover);
  assert.ok(launcher);

  initializeDemo();
  controlsButton.click();
  assert.equal(controlsButton.getAttribute("aria-expanded"), "true");
  addressButton.click();

  assert.equal(popover.hidden, true);
  assert.equal(launcher.hidden, false);
  assert.equal(controlsButton.getAttribute("aria-expanded"), "false");
});

test("Escape closes Site controls and restores focus to its button", () => {
  const dom = parseHTML(ShaarDemo());
  Object.assign(globalThis, {
    document: dom.document,
    Element: dom.Element,
    HTMLElement: dom.HTMLElement,
    HTMLButtonElement: dom.HTMLButtonElement,
    HTMLImageElement: dom.HTMLImageElement,
    HTMLInputElement: dom.HTMLInputElement,
  });

  const button = dom.document.querySelector<HTMLButtonElement>("[data-controls]");
  const popover = dom.document.querySelector<HTMLElement>(".demo-popover");
  assert.ok(button);
  assert.ok(popover);
  let focusCalls = 0;
  button.focus = () => {
    focusCalls += 1;
  };

  initializeDemo();
  button.click();
  assert.equal(popover.hidden, false);

  const keyEvent = new dom.Event("keydown", { bubbles: true });
  Object.defineProperty(keyEvent, "key", { value: "Escape" });
  dom.document.dispatchEvent(keyEvent);

  assert.equal(popover.hidden, true);
  assert.equal(button.getAttribute("aria-expanded"), "false");
  assert.equal(focusCalls, 1);
});

test("Site controls focus the first switch and distinguish back-tab from leaving the demo", () => {
  const dom = parseHTML(`<main>${ShaarDemo()}<a href="#outside">Next section</a></main>`);
  Object.assign(globalThis, { document: dom.document, Element: dom.Element });
  const trigger = dom.document.querySelector<HTMLButtonElement>("[data-controls]");
  const first = dom.document.querySelector<HTMLButtonElement>(".demo-switch");
  const popover = dom.document.querySelector<HTMLElement>(".demo-popover");
  const outside = dom.document.querySelector<HTMLAnchorElement>("a");
  assert.ok(trigger && first && popover && outside);
  const focus: string[] = [];
  first.focus = () => focus.push("first");
  trigger.focus = () => focus.push("trigger");

  initializeDemo();
  trigger.click();
  assert.deepEqual(focus, ["first"]);
  first.dispatchEvent(new dom.Event("focusin", { bubbles: true }));
  assert.equal(popover.hidden, false);
  const backTab = new dom.Event("keydown", { bubbles: true, cancelable: true });
  Object.assign(backTab, { key: "Tab", shiftKey: true });
  first.dispatchEvent(backTab);
  assert.equal(backTab.defaultPrevented, true);
  assert.equal(popover.hidden, true);
  assert.deepEqual(focus, ["first", "trigger"]);

  trigger.click();
  outside.dispatchEvent(new dom.Event("focusin", { bubbles: true }));
  assert.equal(trigger.getAttribute("aria-expanded"), "false");
  assert.equal(popover.hidden, true);
  assert.deepEqual(focus, ["first", "trigger", "first"]);
});

test("site permission switches persist per origin and clear site data separately from reload", () => {
  const dom = parseHTML(ShaarDemo());
  Object.assign(globalThis, {
    document: dom.document,
    Element: dom.Element,
    HTMLElement: dom.HTMLElement,
    HTMLButtonElement: dom.HTMLButtonElement,
    HTMLImageElement: dom.HTMLImageElement,
    HTMLInputElement: dom.HTMLInputElement,
  });
  const controls = dom.document.querySelector<HTMLButtonElement>("[data-controls]");
  const clear = dom.document.querySelector<HTMLButtonElement>("[data-clear-site-data]");
  const status = dom.document.querySelector<HTMLElement>("[data-site-status]");
  const toggle = dom.document.querySelector<HTMLButtonElement>('.demo-switch[aria-label="Camera"]');
  const address = dom.document.querySelector<HTMLButtonElement>(".demo-address");
  assert.ok(controls && clear && status && toggle && address);
  let statusFocusCalls = 0;
  status.focus = () => {
    statusFocusCalls += 1;
  };

  initializeDemo();
  controls.click();
  assert.match(status.textContent ?? "", /only affect this preview/);
  toggle.click();
  assert.equal(toggle.getAttribute("aria-pressed"), "true");
  clear.click();
  assert.equal(statusFocusCalls, 1);
  assert.equal(dom.document.querySelector<HTMLElement>(".demo-popover")?.hidden, false);
  assert.equal(clear.disabled, true);
  assert.match(status.textContent ?? "", /cleared for arcusis\.com in preview/);

  address.click();
  const githubResult = dom.document.querySelector<HTMLElement>(
    '.demo-results [data-space="0"][data-tab="1"]',
  );
  assert.ok(githubResult);
  githubResult.click();
  controls.click();
  const githubToggle = dom.document.querySelector<HTMLButtonElement>(
    '.demo-switch[aria-label="Camera"]',
  );
  assert.equal(githubToggle?.getAttribute("aria-pressed"), "false");

  assert.equal(clear.disabled, false);
  dom.document.querySelector<HTMLButtonElement>('.demo-tab[data-space="0"][data-tab="0"]')?.click();
  controls.click();
  assert.equal(toggle.getAttribute("aria-pressed"), "true");
  assert.equal(clear.disabled, true);
  assert.equal(dom.document.querySelector<HTMLElement>(".demo-popover")?.hidden, false);
  const reload = dom.document.querySelector<HTMLButtonElement>("[data-reload]");
  assert.ok(reload);
  let reloadFocusCalls = 0;
  controls.focus = () => {
    reloadFocusCalls += 1;
  };
  reload.click();
  assert.equal(reloadFocusCalls, 1);
  assert.equal(dom.document.querySelector(".demo-page")?.classList.contains("is-reloading"), true);
});

test("capture dimensions match inspected page assets", () => {
  const document = parseHTML(ShaarDemo()).document;
  for (const image of document.querySelectorAll<HTMLImageElement>(".demo-page-image")) {
    assert.equal(image.getAttribute("width"), "1600");
    assert.equal(image.getAttribute("height"), "1085");
  }
});
