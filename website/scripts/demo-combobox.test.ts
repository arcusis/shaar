// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { ShaarDemo } from "../src/components/demo";
import { initializeDemo } from "../src/demo";

test("search launcher exposes its listbox and active result to assistive technology", () => {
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
  const input = dom.document.querySelector<HTMLInputElement>(".demo-launcher input");
  const results = dom.document.querySelector<HTMLElement>(".demo-results");
  assert.ok(trigger);
  assert.ok(input);
  assert.ok(results);

  initializeDemo();
  assert.equal(input.getAttribute("role"), "combobox");
  assert.equal(input.getAttribute("aria-controls"), results.id);
  assert.equal(
    results.getAttribute("aria-labelledby"),
    dom.document.querySelector(".demo-launcher-label")?.id,
  );
  trigger.click();
  assert.equal(input.getAttribute("aria-expanded"), "true");

  const activeId = input.getAttribute("aria-activedescendant");
  assert.ok(activeId);
  assert.equal(results.querySelector(`#${activeId}`)?.getAttribute("aria-selected"), "true");

  const keyEvent = new dom.Event("keydown", { bubbles: true });
  Object.defineProperty(keyEvent, "key", { value: "ArrowDown" });
  input.dispatchEvent(keyEvent);
  const nextActiveId = input.getAttribute("aria-activedescendant");
  assert.notEqual(nextActiveId, activeId);
  assert.equal(results.querySelector(`#${nextActiveId}`)?.getAttribute("aria-selected"), "true");
});

test("no-match search announces status and Enter keeps query open without a fake option", () => {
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
  const input = dom.document.querySelector<HTMLInputElement>(".demo-launcher input");
  const launcher = dom.document.querySelector<HTMLElement>(".demo-launcher");
  const results = dom.document.querySelector<HTMLElement>(".demo-results");
  const status = dom.document.querySelector<HTMLElement>("[data-no-matches]");
  assert.ok(trigger && input && launcher && results && status);

  initializeDemo();
  trigger.click();
  input.value = "no matching site";
  input.dispatchEvent(new dom.Event("input", { bubbles: true }));

  assert.equal(status.getAttribute("role"), "status");
  assert.equal(status.hidden, false);
  assert.equal(results.querySelectorAll('[role="option"]').length, 0);
  const enter = new dom.Event("keydown", { bubbles: true });
  Object.defineProperty(enter, "key", { value: "Enter" });
  input.dispatchEvent(enter);

  assert.equal(launcher.hidden, false);
  assert.equal(input.value, "no matching site");
  assert.equal(results.querySelectorAll('[role="option"]').length, 0);
});

test("launcher label and preview hint stay scoped to actual interactive behavior", () => {
  const document = parseHTML(ShaarDemo()).document;
  globalThis.document = document;
  assert.equal(document.querySelector(".demo-launcher-label")?.textContent, "Search open tabs");
  const input = document.querySelector<HTMLInputElement>(".demo-launcher input");
  assert.equal(input?.getAttribute("aria-label"), null);
  assert.equal(input?.getAttribute("placeholder"), null);
  assert.equal(document.querySelector<HTMLElement>(".demo-hint")?.hidden, true);
  assert.match(document.querySelector("noscript")?.textContent ?? "", /Enable JavaScript/);
  for (const button of document.querySelectorAll("button"))
    assert.ok(button.closest("[inert], [hidden]"), "static preview has no active controls");
  assert.equal(document.querySelectorAll(".demo-page-image:not([hidden])").length, 1);
  assert.equal(document.querySelector(".demo-page")?.closest("[inert]"), null);
  initializeDemo();
  assert.equal(document.querySelector("[data-demo] [inert]"), null);
  assert.equal(document.querySelector<HTMLElement>(".demo-hint")?.hidden, false);
  assert.match(document.querySelector(".demo-hint")?.textContent ?? "", /Interactive preview/);
  assert.doesNotMatch(document.querySelector(".demo-hint")?.textContent ?? "", /working copy/);
});
