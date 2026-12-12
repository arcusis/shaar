// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { HomePage } from "../src/components/home";
import { Navigation } from "../src/components/navigation";
import { initializeMenu } from "../src/menu";

test("skip links land beyond both home navigation bars and the document header", () => {
  const home = parseHTML(HomePage()).document;
  const target = home.querySelector(".skip-link")?.getAttribute("href");
  const heading = home.querySelector('main h1[tabindex="-1"]');
  assert.ok(target);
  assert.ok(heading);
  assert.equal(home.querySelector(target), heading);
  assert.ok(home.querySelector("main#main"));
  const page = parseHTML(Navigation("/privacy/")).document;
  assert.equal(page.querySelector(".skip-link")?.getAttribute("href"), "#main");
});

test("mobile navigation opens and Escape closes it with focus restored", () => {
  const document = parseHTML(Navigation("/privacy/")).document;
  const button = document.querySelector<HTMLButtonElement>(".menu-control");
  const navigation = document.querySelector<HTMLElement>(".mobile-nav");
  assert.ok(button);
  assert.ok(navigation);
  let focusCalls = 0;
  button.focus = () => {
    focusCalls += 1;
  };

  initializeMenu(document);
  assert.equal(button.hidden, false);
  button.click();
  assert.equal(navigation.dataset.open, "true");
  assert.equal(button.getAttribute("aria-expanded"), "true");
  assert.equal(button.textContent, "Close");

  const window = document.defaultView;
  assert.ok(window);
  const keyboardEvent = new window.Event("keydown", { bubbles: true });
  Object.defineProperty(keyboardEvent, "key", { value: "Escape" });
  document.dispatchEvent(keyboardEvent);

  assert.equal(navigation.dataset.open, undefined);
  assert.equal(button.getAttribute("aria-expanded"), "false");
  assert.equal(button.textContent, "Menu");
  assert.equal(focusCalls, 1);

  button.click();
  navigation.querySelector<HTMLAnchorElement>('a[aria-current="page"]')?.click();
  assert.equal(navigation.dataset.open, undefined);
  assert.equal(button.getAttribute("aria-expanded"), "false");

  const firstLink = navigation.querySelector<HTMLAnchorElement>("a");
  const outside = document.querySelector(".skip-link");
  assert.ok(firstLink);
  assert.ok(outside);
  button.click();
  const focusIntoMenu = new window.Event("focusout", { bubbles: true });
  Object.defineProperty(focusIntoMenu, "relatedTarget", { value: firstLink });
  button.dispatchEvent(focusIntoMenu);
  assert.equal(navigation.dataset.open, "true");

  const focusOutsideMenu = new window.Event("focusout", { bubbles: true });
  Object.defineProperty(focusOutsideMenu, "relatedTarget", { value: outside });
  firstLink.dispatchEvent(focusOutsideMenu);
  assert.equal(navigation.dataset.open, undefined);
  assert.equal(button.getAttribute("aria-expanded"), "false");

  button.click();
  outside.dispatchEvent(new window.Event("pointerdown", { bubbles: true }));
  assert.equal(navigation.dataset.open, undefined);
  assert.equal(button.getAttribute("aria-expanded"), "false");
});

test("home hero exposes a working mobile navigation menu control", () => {
  const document = parseHTML(HomePage()).document;
  const heroButton = document.querySelector<HTMLButtonElement>(
    '.hero-nav .menu-control[aria-controls="hero-mobile-navigation"]',
  );
  const heroNav = document.getElementById("hero-mobile-navigation");
  assert.ok(heroButton);
  assert.ok(heroNav);

  initializeMenu(document);
  assert.equal(heroButton.hidden, false);
  heroButton.click();
  assert.equal(heroNav.dataset.open, "true");
  assert.equal(heroButton.getAttribute("aria-expanded"), "true");
  heroNav.querySelector("a")?.click();
  assert.equal(heroNav.dataset.open, undefined);
  assert.equal(heroButton.getAttribute("aria-expanded"), "false");
});
