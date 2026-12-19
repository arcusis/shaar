// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import assert from "node:assert/strict";
import test from "node:test";
import { parseHTML } from "linkedom";
import { Landscape, SkyControl } from "../src/components/landscape";
import { startScene } from "../src/scene";
import { mix, skyState } from "../src/sky";

test("the daylight and moon presets frame the light inside the gateway at any time", () => {
  const winterNight = new Date("2026-12-21T22:00:00Z");
  const summerDay = new Date("2026-06-21T10:00:00Z");
  for (const mode of ["sun", "moon"] as const) {
    const state = skyState(mode, winterNight);
    assert.deepEqual(state, skyState(mode, summerDay));
    assert.equal(state.night, mode === "moon");
    const { x, y } = state[mode];
    // The narrowest visible part of the arch in the 1600 × 900 projection.
    assert.ok(x >= 1220 && x <= 1255 && y >= 540 && y <= 610);
  }
  assert.equal(skyState("auto", winterNight).night, true);
  assert.equal(skyState("auto", summerDay).night, false);
});

test("the foreground is available before scripts run, without exposing inert sky controls", () => {
  const { document } = parseHTML(Landscape() + SkyControl());
  const gateway = document.querySelector("img.gateway");
  assert.ok(gateway);
  assert.equal(gateway.getAttribute("src"), "/assets/shaar.webp");
  const phone = gateway.closest("picture")?.querySelector("source");
  assert.equal(phone?.getAttribute("srcset"), "/assets/shaar-small.webp");
  assert.equal(phone?.getAttribute("media"), "(max-width: 30rem)");
  assert.ok(gateway.closest('[aria-hidden="true"]'));
  assert.equal(gateway.getAttribute("fetchpriority"), "high");
  assert.notEqual(gateway.getAttribute("loading"), "lazy");
  assert.equal(gateway.getAttribute("alt"), "");
  assert.ok(document.querySelector(".sky-control[hidden]"));
});

function scene(cached = true) {
  const { document, Event, EventTarget } = parseHTML(
    `<section class="hero-frame">${Landscape()}${SkyControl()}</section>`,
  );
  const hero = document.querySelector(".hero-frame");
  const landscape = document.querySelector<HTMLElement>("[data-landscape]");
  const gateway = document.querySelector<HTMLImageElement>(".gateway");
  const canvas = document.querySelector("canvas");
  const control = document.querySelector<HTMLButtonElement>("[data-motion]");
  assert.ok(hero && landscape && canvas && gateway && control);

  const preference = Object.assign(new EventTarget(), { matches: false });
  const frames = new Map<number, FrameRequestCallback>();
  let id = 0;
  let resize!: () => void;
  let intersection!: (entries: { target: Element; isIntersecting: boolean }[]) => void;
  Object.assign(globalThis, {
    document,
    window: {
      innerWidth: 1600,
      innerHeight: 900,
      devicePixelRatio: 1,
      matchMedia: () => preference,
    },
    IntersectionObserver: class {
      constructor(callback: typeof intersection) {
        intersection = callback;
      }
      observe() {}
    },
    ResizeObserver: class {
      constructor(callback: typeof resize) {
        resize = callback;
      }
      observe() {}
    },
    requestAnimationFrame(callback: FrameRequestCallback) {
      frames.set(++id, callback);
      return id;
    },
    cancelAnimationFrame: (frame: number) => frames.delete(frame),
  });
  const colors = new Set<string>();
  let clears = 0;
  const context = {
    fillStyle: "",
    fill: () => colors.add(context.fillStyle),
    clearRect() {
      clears++;
      colors.clear();
    },
    setTransform() {},
    beginPath() {},
    moveTo() {},
    quadraticCurveTo() {},
    ellipse() {},
    arc() {},
  };
  Object.assign(canvas, {
    getContext: () => context,
    getBoundingClientRect: () => ({ width: 1600, left: 0, top: 522 }),
  });
  Object.assign(gateway, { complete: cached, naturalWidth: cached ? 1600 : 0 });
  const update = startScene(canvas, skyState("sun", new Date()));
  const visible = (target: Element, isIntersecting: boolean) =>
    intersection([{ target, isIntersecting }]);
  visible(hero, true);
  visible(canvas, true);
  return {
    hero,
    landscape,
    gateway,
    canvas,
    control,
    document,
    Event,
    frames,
    colors,
    clears: () => clears,
    resize,
    visible,
    update,
    reduce(matches: boolean) {
      preference.matches = matches;
      preference.dispatchEvent(Object.assign(new Event("change"), { matches }));
    },
    tick(now: number) {
      const pending = [...frames.values()];
      frames.clear();
      for (const callback of pending) callback(now);
    },
  };
}

test("grass waits for the meadow, clears after an image failure and recovers on load", () => {
  const s = scene(false);
  assert.equal(s.frames.size, 0);
  assert.ok(s.landscape.hasAttribute("data-playing"));
  Object.assign(s.gateway, { complete: true, naturalWidth: 1600 });
  s.gateway.dispatchEvent(new s.Event("load"));
  assert.equal(s.frames.size, 1);
  s.tick(100);
  assert.ok(s.colors.size);
  s.gateway.dispatchEvent(new s.Event("error"));
  assert.equal(s.frames.size, 0);
  assert.equal(s.colors.size, 0);
  s.gateway.dispatchEvent(new s.Event("load"));
  assert.equal(s.frames.size, 1);
});

test("a visible sky can animate without running an offscreen canvas after tab changes", () => {
  const s = scene();
  s.visible(s.canvas, false);
  assert.equal(s.frames.size, 0);
  Object.assign(s.document, { hidden: true });
  s.document.dispatchEvent(new s.Event("visibilitychange"));
  assert.equal(s.landscape.hasAttribute("data-playing"), false);
  Object.assign(s.document, { hidden: false });
  s.document.dispatchEvent(new s.Event("visibilitychange"));
  assert.ok(s.landscape.hasAttribute("data-playing"));
  assert.equal(s.frames.size, 0);
  s.visible(s.canvas, true);
  assert.equal(s.frames.size, 1);
});

test("pause holds motion through resize and preference changes while sky still tints grass", () => {
  const s = scene();
  s.control.click();
  assert.equal(s.frames.size, 0);
  assert.equal(s.landscape.hasAttribute("data-playing"), false);
  assert.equal(s.control.getAttribute("aria-label"), "Play landscape");
  const night = skyState("moon", new Date());
  s.update({ ...night, land: 0.73 });
  assert.ok(s.colors.has(mix("#bcd593", "#fff4a0", 0.5)));
  s.update(night);
  assert.ok(s.colors.has("#bcd593"));
  s.reduce(true);
  const before = s.clears();
  s.resize();
  assert.equal(s.clears(), before + 1);
  s.reduce(false);
  assert.equal(s.frames.size, 0);
  s.control.click();
  assert.equal(s.frames.size, 1);
});

test("pointer moves both layers, leave eases back and reduced motion resets both axes", () => {
  const s = scene();
  const move = () =>
    s.hero.dispatchEvent(Object.assign(new s.Event("pointermove"), { clientX: 0, clientY: 0 }));
  move();
  s.tick(100);
  assert.equal(s.landscape.style.getPropertyValue("--pan"), "1.12px");
  assert.equal(s.landscape.style.getPropertyValue("--pan-y"), "0.56px");
  s.hero.dispatchEvent(new s.Event("pointerleave"));
  assert.equal(s.frames.size, 1);
  s.tick(140);
  assert.equal(s.landscape.style.getPropertyValue("--pan-y"), "0.48px");
  s.reduce(true);
  assert.ok(s.control.hidden);
  assert.equal(s.frames.size, 0);
  assert.equal(s.landscape.style.getPropertyValue("--pan"), "");
  assert.equal(s.landscape.style.getPropertyValue("--pan-y"), "");
  move();
  assert.equal(s.frames.size, 0);
  s.reduce(false);
  assert.equal(s.frames.size, 1);
});
