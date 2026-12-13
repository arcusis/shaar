// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { mix, type SkyState } from "./sky";
import { GRASS_TOP, groundHeight, pathClearance, SCENE_HEIGHT, SCENE_WIDTH } from "./terrain";

function easePan(current: number, target: number): number {
  const distance = target - current;
  return Math.abs(distance) < 0.02 ? target : current + distance * 0.14;
}

// The still render provides the density and occlusion. Only the longer blades
// need to move. Tufts share a gust, with a small spring response to the pointer.
const foliage = [
  ["#285728", "#438933", "#8daf31", "#cddd50", "#fff4a0"],
  ["#102d2d", "#194638", "#417242", "#719451", "#bcd593"],
];

function grassColors(land: number): string[] {
  // The sky palette ranges from 46% brightness at night to 100% by day.
  const daylight = (land - 0.46) / 0.54;
  return foliage[1].map((night, index) => mix(night, foliage[0][index], daylight));
}

function seeded(seed: number): () => number {
  let state = seed;
  return () => {
    state = (state * 1664525 + 1013904223) % 4294967296;
    return state / 4294967296;
  };
}

function makeTufts() {
  const next = seeded(17);
  const result = [];
  for (let i = 0; i < 420; i++) {
    const x = next() * SCENE_WIDTH;
    const depth = 0.05 + next() ** 0.7 * 1.04;
    const margin = pathClearance(x, depth);
    if (margin < 9) continue;
    const y = groundHeight(x, depth);
    const height = (9 + 65 * depth ** 1.8) * (0.6 + next() * 0.68) * Math.min(1, margin / 52);
    const shade = Math.floor(Math.min(2, 2.5 - 2 * depth + next()));
    result.push({
      x,
      y,
      height,
      shade,
      phase: next() * Math.PI * 2,
      bend: 0,
      seedHead: next() < 0.12,
    });
  }
  return result.sort((a, b) => a.y - b.y);
}

export function startScene(
  canvas: HTMLCanvasElement,
  initial: SkyState,
): (state: SkyState) => void {
  const hero = canvas.closest<HTMLElement>(".hero-frame");
  const landscape = canvas.closest<HTMLElement>("[data-landscape]");
  const gateway = landscape?.querySelector<HTMLImageElement>(".gateway");
  const control = hero?.querySelector<HTMLButtonElement>("[data-motion]");
  const context = canvas.getContext("2d");
  if (!hero || !landscape || !gateway || !control || !context) return () => {};

  const motionPreference = window.matchMedia("(prefers-reduced-motion: reduce)");
  let paused = false;
  let sky = initial;
  let shades = grassColors(sky.land);
  let frame = 0;
  let previousTime = 0;
  let elapsed = 0;
  let heroVisible = false;
  let canvasVisible = false;
  let imageReady = gateway.complete && gateway.naturalWidth > 0;
  const pointer = { x: -9999, y: -9999, targetX: 0, targetY: 0 };
  let panX = 0;
  let panY = 0;
  let scale = 1;
  const tufts = makeTufts();
  let visibleTufts = tufts;
  const next = seeded(43);
  const lights = Array.from({ length: 30 }, () => ({
    x: next() * SCENE_WIDTH,
    y: 586 + next() * 244,
    phase: next() * Math.PI * 2,
  }));

  const draw = () => {
    const seconds = elapsed / 1000;
    context.clearRect(0, GRASS_TOP, SCENE_WIDTH, SCENE_HEIGHT - GRASS_TOP);
    const pointerX = (pointer.x - panX) * scale;
    const pointerY = GRASS_TOP + (pointer.y - panY) * scale;
    for (const tuft of visibleTufts) {
      const { x, y, height, phase, shade } = tuft;
      const dx = x - pointerX;
      const dy = y - height * 0.5 - pointerY;
      const reach = Math.max(0, 1 - (dx * dx + dy * dy) / 10000);
      if (!paused) tuft.bend += ((Math.sign(dx) || 1) * reach - tuft.bend) * 0.23;
      const gust = Math.sin(x * 0.012 - seconds * 1.55 + y * 0.02);
      const breeze = 0.23 + gust * 0.16 + Math.sin(seconds * 2.8 + phase) * 0.07;
      for (let blade = -1; blade <= 1; blade++) {
        const h = height * (blade === 0 ? 1 : 0.73);
        const lean = (breeze + blade * 0.42 + tuft.bend * 0.9) * h;
        const tip = y - h / Math.sqrt(1 + (lean / h) ** 2 * 0.54);
        const mid = x + lean * 0.28;
        const halfWidth = 0.5 + h * 0.022;
        context.fillStyle = shades[shade + (blade === 0 ? 1 : 0)];
        context.beginPath();
        context.moveTo(x - halfWidth, y);
        context.quadraticCurveTo(mid - halfWidth, y - 0.55 * h, x + lean, tip);
        context.quadraticCurveTo(mid + halfWidth, y - 0.55 * h, x + halfWidth, y);
        context.fill();
        if (blade === 0 && tuft.seedHead) {
          context.fillStyle = shades[4];
          context.beginPath();
          context.ellipse(
            x + lean,
            tip,
            halfWidth * 0.74,
            h * 0.12,
            Math.atan2(lean, h),
            0,
            Math.PI * 2,
          );
          context.fill();
        }
      }
    }
    if (sky.stars < 0.3) return;
    for (const light of lights) {
      const x = light.x + Math.cos(seconds + light.phase) * 10;
      const y = light.y + Math.sin(seconds * 0.8 + light.phase) * 12;
      context.globalAlpha = sky.stars * (0.5 + 0.5 * Math.sin(seconds * 2 + light.phase));
      context.fillStyle = "#dcff8559";
      context.beginPath();
      context.arc(x, y, 5, 0, Math.PI * 2);
      context.fill();
      context.fillStyle = "#f8ffd3";
      context.beginPath();
      context.arc(x, y, 1.9, 0, Math.PI * 2);
      context.fill();
    }
    context.globalAlpha = 1;
  };

  const canDraw = () => canvasVisible && imageReady && !document.hidden;
  const moving = () => !paused && !motionPreference.matches && !document.hidden;
  const loop = (now: number) => {
    frame = 0;
    if (!canDraw() || !moving()) return;
    // No benefit from painting an ambient breeze at ProMotion refresh rates.
    if (!previousTime || now - previousTime >= 1000 / 30 - 1) {
      elapsed += previousTime ? Math.min(64, now - previousTime) : 0;
      previousTime = now;
      if (panX !== pointer.targetX || panY !== pointer.targetY) {
        panX = easePan(panX, pointer.targetX);
        panY = easePan(panY, pointer.targetY);
        landscape.style.setProperty("--pan", `${panX.toFixed(2)}px`);
        landscape.style.setProperty("--pan-y", `${panY.toFixed(2)}px`);
      }
      draw();
    }
    frame = requestAnimationFrame(loop);
  };

  // On short screens the sky can be visible while the lawn is still below the fold.
  const syncPlayback = () => {
    landscape.toggleAttribute("data-playing", heroVisible && moving());
    if (canDraw() && moving()) {
      if (!frame) frame = requestAnimationFrame(loop);
    } else {
      if (frame) cancelAnimationFrame(frame);
      frame = 0;
      previousTime = 0;
      if (canDraw()) draw();
    }
  };
  const resetPointer = () => {
    pointer.x = -9999;
    pointer.y = -9999;
    pointer.targetX = 0;
    pointer.targetY = 0;
  };

  motionPreference.addEventListener("change", ({ matches }) => {
    if (matches) {
      resetPointer();
      panX = 0;
      panY = 0;
      landscape.style.removeProperty("--pan");
      landscape.style.removeProperty("--pan-y");
      for (const tuft of tufts) tuft.bend = 0;
    }
    control.hidden = matches;
    syncPlayback();
  });
  control.hidden = motionPreference.matches;
  control.addEventListener("click", () => {
    paused = !paused;
    control.toggleAttribute("data-paused", paused);
    control.title = paused ? "Play landscape" : "Pause landscape";
    control.setAttribute("aria-label", control.title);
    syncPlayback();
  });

  hero.addEventListener("pointermove", (event) => {
    if (!canDraw() || !moving() || event.pointerType === "touch") return;
    const bounds = canvas.getBoundingClientRect();
    pointer.x = event.clientX - bounds.left + panX;
    pointer.y = event.clientY - bounds.top + panY;
    pointer.targetX = (0.5 - event.clientX / window.innerWidth) * 16;
    pointer.targetY = (0.5 - event.clientY / window.innerHeight) * 8;
  });
  hero.addEventListener("pointerleave", resetPointer);

  gateway.addEventListener("load", () => {
    imageReady = gateway.naturalWidth > 0;
    syncPlayback();
  });
  gateway.addEventListener("error", () => {
    imageReady = false;
    context.clearRect(0, GRASS_TOP, SCENE_WIDTH, SCENE_HEIGHT - GRASS_TOP);
    syncPlayback();
  });
  const visibility = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (entry.target === hero) heroVisible = entry.isIntersecting;
      if (entry.target === canvas) canvasVisible = entry.isIntersecting;
    }
    syncPlayback();
  });
  visibility.observe(hero);
  visibility.observe(canvas);
  document.addEventListener("visibilitychange", syncPlayback);

  const resize = () => {
    const bounds = canvas.getBoundingClientRect();
    if (!bounds.width) return;
    scale = SCENE_WIDTH / bounds.width;
    const left = -bounds.left * scale - 100;
    const right = left + window.innerWidth * scale + 200;
    visibleTufts = tufts.filter(({ x }) => x > left && x < right);
    const width = Math.min(3200, Math.round(bounds.width * Math.min(2, window.devicePixelRatio)));
    const height = Math.round((width * (SCENE_HEIGHT - GRASS_TOP)) / SCENE_WIDTH);
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    const ratio = width / SCENE_WIDTH;
    context.setTransform(ratio, 0, 0, ratio, 0, -GRASS_TOP * ratio);
    syncPlayback();
  };
  const sizes = new ResizeObserver(resize);
  sizes.observe(hero);
  sizes.observe(canvas);
  resize();

  return (state: SkyState) => {
    sky = state;
    shades = grassColors(sky.land);
    if (!moving() && canDraw()) draw();
  };
}
