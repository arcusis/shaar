// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Projection of the rendered meadow, in the same 1600 × 900 camera frame as the SVG.
// Depth runs from 0 on the crest to 1 at the near edge. Keep the animated tufts
// on the hillside, with a small margin for the irregular edges of the path.
export const SCENE_WIDTH = 1600;
export const SCENE_HEIGHT = 900;
export const GRASS_TOP = 522;

export function groundHeight(x: number, depth: number): number {
  const hill = (center: number, radius: number) => Math.exp(-(((x - center) / radius) ** 2));
  const crest = 706 - 136 * hill(1166, 396) - 54 * hill(60, 213) + 11 * Math.sin(x * 0.007);
  const folds = -14 * Math.sin(x * 0.009 + 5 * depth) + 10 * Math.sin(x * 0.005 - 5 * depth);
  return crest + (SCENE_HEIGHT - crest) * depth + Math.sin(depth * Math.PI) * folds;
}

export function pathClearance(x: number, depth: number): number {
  const t = Math.max(0, Math.min(1, (depth - 0.018) / 0.982));
  const center = 1160 - 90 * Math.sin(2.4 * Math.PI * t) - 188 * t * t;
  const halfWidth = 22 + 76 * t + 36 * t * t;
  return Math.abs(x - center) - halfWidth;
}
