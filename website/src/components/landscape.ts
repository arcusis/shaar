// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { GRASS_TOP, SCENE_HEIGHT, SCENE_WIDTH } from "../terrain";

// One projection for the still scene, the clock-driven sky and the live foreground.
// Render the whole landscape without requiring JavaScript or a canvas context.
function Horizon(): string {
  return `<svg class="landscape-art" viewBox="0 0 ${SCENE_WIDTH} ${SCENE_HEIGHT}" focusable="false">
    <defs>
      <radialGradient id="sun-glow">
        <stop stop-color="#fffde8"/><stop offset=".28" stop-color="#fff1b2" stop-opacity=".85"/><stop offset="1" stop-color="#fff1b2" stop-opacity="0"/>
      </radialGradient>
      <radialGradient id="moon-glow">
        <stop stop-color="#e8eeff" stop-opacity=".58"/><stop offset="1" stop-color="#bedaff" stop-opacity="0"/>
      </radialGradient>
      <linearGradient id="cloud" x2="0" y2="1">
        <stop stop-color="#fffefa" stop-opacity=".96"/><stop offset="1" stop-color="#fffefa" stop-opacity=".1"/>
      </linearGradient>
      <path id="wisp" d="M0 31Q30 18 56 23Q78 1 109 16C122 -6 153 -11 178 9Q210 6 218 21Q249 16 277 28Q194 43 0 31"/>
    </defs>
    <path class="stars" stroke="#fffdee" stroke-linecap="round" stroke-width="3" d="M101 252h.1M155 460h.1M271 175h.1M478 327h.1M515 93h.1M562 468h.1M621 129h.1M704 284h.1M732 190h.1M761 415h.1M818 327h.1M859 142h.1M880 236h.1M898 92h.1M927 381h.1M945 254h.1M967 319h.1M1055 170h.1M1076 213h.1M1124 109h.1M1212 167h.1M1268 206h.1M1287 69h.1M1333 272h.1M1380 191h.1M1394 362h.1M1442 225h.1M1483 99h.1M1529 304h.1M1560 164h.1"/>
    <g class="stars"><path class="meteor" d="M0 0l90 -30" stroke="url(#cloud)" stroke-width="2" stroke-linecap="round"/></g>
    <g class="clouds" fill="url(#cloud)">
      <use href="#wisp" transform="translate(748 283) scale(.78)"/>
      <use href="#wisp" transform="translate(1284 195) scale(1.33)"/>
      <use href="#wisp" transform="translate(1437 332) scale(.55)"/>
      <use href="#wisp" transform="translate(-110 454) scale(1.1)"/>
    </g>
    <g class="sun-body" data-sun transform="translate(1238 578)">
      <circle r="115" fill="url(#sun-glow)"/>
    </g>
    <g class="moon-body" data-moon transform="translate(1238 578)">
      <circle r="152" fill="url(#moon-glow)"/>
      <path d="M10 -41A42 42 0 1 0 41 10A37 37 0 0 1 10 -41" fill="#fffbe5"/>
    </g>
    <g class="birds" fill="#173f40">
      <path d="M867 339q8 -3 15 3q4 -8 15 -9q-10 4 -14 13q-6 -6 -16 -7M917 319q8 0 12 5q7 -5 13 -4q-7 1 -13 7q-5 -5 -12 -8M914 355q6 0 9 4q5 -4 11 -3q-7 2 -11 6q-3 -4 -9 -7"/>
    </g>
  </svg>`;
}

// Phones get their own file by width. With srcset and sizes, a phone with a 3x screen would
// still pick the desktop image, because the landscape is wider than the screen.
export function Landscape(): string {
  return `<div class="landscape" data-landscape aria-hidden="true">
    <div class="landscape-world">
      <div class="meadow">
        <picture>
          <source media="(max-width: 30rem)" srcset="/assets/shaar-small.webp" width="1440" height="672">
          <img class="gateway" src="/assets/shaar.webp" width="2250" height="1050" alt="" fetchpriority="high">
        </picture>
        ${Horizon()}
        <canvas class="scene-canvas" width="${SCENE_WIDTH}" height="${SCENE_HEIGHT - GRASS_TOP}"></canvas>
      </div>
    </div>
  </div>`;
}

export function SkyControl(): string {
  return `<div class="sky-control" role="group" aria-label="Landscape" hidden>
    <button type="button" data-sky="auto" aria-pressed="true">Jerusalem time</button>
    <button type="button" data-sky="sun" aria-pressed="false" aria-label="Sun" title="Sun">
      <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5"/></svg>
    </button>
    <button type="button" data-sky="moon" aria-pressed="false" aria-label="Moon" title="Moon">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M21 13.3A9 9 0 0 1 10.7 3 9 9 0 1 0 21 13.3Z"/></svg>
    </button>
    <button type="button" data-motion aria-label="Pause landscape" title="Pause landscape" hidden>
      <svg viewBox="0 0 24 24" aria-hidden="true"><path class="pause" d="M9 6v12m6-12v12"/><path class="play" d="M8 5v14l11-7Z"/></svg>
    </button>
  </div>`;
}
