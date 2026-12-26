// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { ShaarDemo } from "../src/components/demo";
import { initializeDemo } from "../src/demo";

test("address launcher keeps its visible host as its accessible name", () => {
  const dom = parseHTML(ShaarDemo());
  const trigger = dom.document.querySelector<HTMLButtonElement>(".demo-address");

  assert.ok(trigger);
  assert.equal(trigger.getAttribute("aria-label"), null);
  assert.equal(trigger.querySelector("[data-host]")?.textContent, "arcusis.com");
});

test("Escape from the search launcher restores focus to its trigger", () => {
  const dom = parseHTML(ShaarDemo());
  Object.assign(globalThis, {
    document: dom.document,
    Element: dom.Element,
    HTMLElement: dom.HTMLElement,
    HTMLButtonElement: dom.HTMLButtonElement,
    HTMLImageElement: dom.HTMLImageElement,
    HTMLInputElement: dom.HTMLInputElement,
  });
  const trigger = dom.document.querySelector<HTMLButtonElement>("[data-launcher]");
  const launcher = dom.document.querySelector<HTMLElement>(".demo-launcher");
  const input = dom.document.querySelector<HTMLInputElement>(".demo-launcher input");
  assert.ok(trigger);
  assert.ok(launcher);
  assert.ok(input);
  let focusCalls = 0;
  trigger.focus = () => {
    focusCalls += 1;
  };

  initializeDemo();
  trigger.click();
  assert.equal(launcher.hidden, false);

  const keyEvent = new dom.Event("keydown", { bubbles: true });
  Object.defineProperty(keyEvent, "key", { value: "Escape" });
  input.dispatchEvent(keyEvent);

  assert.equal(launcher.hidden, true);
  assert.equal(focusCalls, 1);

  trigger.click();
  launcher.querySelector<HTMLButtonElement>(".demo-close")?.click();
  assert.equal(launcher.hidden, true);
  assert.equal(focusCalls, 2);
});

test("choosing cross-Space result restores focus to original launcher trigger", () => {
  const dom = parseHTML(ShaarDemo());
  Object.assign(globalThis, {
    document: dom.document,
    Element: dom.Element,
    HTMLElement: dom.HTMLElement,
    HTMLButtonElement: dom.HTMLButtonElement,
    HTMLImageElement: dom.HTMLImageElement,
    HTMLInputElement: dom.HTMLInputElement,
  });
  const trigger = dom.document.querySelector<HTMLButtonElement>(".demo-address");
  const launcher = dom.document.querySelector<HTMLElement>(".demo-launcher");
  const input = dom.document.querySelector<HTMLInputElement>(".demo-launcher input");
  assert.ok(trigger && launcher && input);
  let focusCalls = 0;
  trigger.focus = () => {
    focusCalls += 1;
  };

  initializeDemo();
  trigger.click();
  const crossSpaceResult = launcher.querySelector<HTMLElement>('[data-space="1"]');
  assert.ok(crossSpaceResult);
  crossSpaceResult.click();

  assert.equal(launcher.hidden, true);
  assert.equal(
    dom.document.querySelector<HTMLElement>('.demo-space[data-space="1"]')?.hidden,
    false,
  );
  assert.equal(focusCalls, 1);
});

test("cross-Space result falls back to visible address when new-tab trigger gets hidden", () => {
  const dom = parseHTML(ShaarDemo());
  Object.assign(globalThis, {
    document: dom.document,
    Element: dom.Element,
    HTMLElement: dom.HTMLElement,
    HTMLButtonElement: dom.HTMLButtonElement,
    HTMLImageElement: dom.HTMLImageElement,
    HTMLInputElement: dom.HTMLInputElement,
  });
  const trigger = dom.document.querySelector<HTMLButtonElement>(".demo-new-tab");
  const address = dom.document.querySelector<HTMLButtonElement>(".demo-address");
  const launcher = dom.document.querySelector<HTMLElement>(".demo-launcher");
  assert.ok(trigger && address && launcher);
  let addressFocusCalls = 0;
  address.focus = () => {
    addressFocusCalls += 1;
  };

  initializeDemo();
  trigger.click();
  const crossSpaceResult = launcher.querySelector<HTMLElement>('[data-space="1"]');
  assert.ok(crossSpaceResult);
  crossSpaceResult.click();

  assert.equal(trigger.closest("[hidden]") !== null, true);
  assert.equal(addressFocusCalls, 1);
});

test("Tab dismisses launcher and returns focus to its trigger", () => {
  const dom = parseHTML(ShaarDemo());
  Object.assign(globalThis, {
    document: dom.document,
    Element: dom.Element,
    HTMLElement: dom.HTMLElement,
    HTMLButtonElement: dom.HTMLButtonElement,
    HTMLImageElement: dom.HTMLImageElement,
    HTMLInputElement: dom.HTMLInputElement,
  });
  const trigger = dom.document.querySelector<HTMLButtonElement>("[data-launcher]");
  const launcher = dom.document.querySelector<HTMLElement>(".demo-launcher");
  const input = dom.document.querySelector<HTMLInputElement>(".demo-launcher input");
  assert.ok(trigger && launcher && input);
  let focusCalls = 0;
  trigger.focus = () => {
    focusCalls += 1;
  };

  initializeDemo();
  trigger.click();
  const shiftTab = new dom.Event("keydown", { bubbles: true, cancelable: true });
  Object.assign(shiftTab, { key: "Tab", shiftKey: true });
  input.dispatchEvent(shiftTab);
  assert.equal(shiftTab.defaultPrevented, false);
  assert.equal(launcher.hidden, false);
  assert.equal(focusCalls, 0);

  const tab = new dom.Event("keydown", { bubbles: true, cancelable: true });
  Object.defineProperty(tab, "key", { value: "Tab" });
  input.dispatchEvent(tab);

  assert.equal(tab.defaultPrevented, true);
  assert.equal(launcher.hidden, true);
  assert.equal(focusCalls, 1);
});
