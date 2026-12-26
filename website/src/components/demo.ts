// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Interactive preview of the Shaar window: switch tabs and Spaces, search open tabs, and try
// simulated site controls. Page content is captured; without JavaScript, first Space stays visible.

import { commandInterfaceName } from "../content";
import { escapeHtml } from "../html";

export interface DemoTab {
  title: string;
  host: string;
  page: string;
}

export interface DemoSpace {
  name: string;
  color: "green" | "blue" | "amber";
  profile: string;
  tabs: DemoTab[];
}

export const demoSpaces: DemoSpace[] = [
  {
    name: "Work",
    color: "green",
    profile: "Work",
    tabs: [
      { title: "Arcusis", host: "arcusis.com", page: "arcusis" },
      { title: "arcusis/shaar", host: "github.com", page: "github" },
    ],
  },
  {
    name: "Hasbara",
    color: "blue",
    profile: "Personal",
    tabs: [{ title: "Hasbara, understand Israel", host: "hasbara.co.il", page: "hasbara" }],
  },
  {
    name: "Freight",
    color: "amber",
    profile: "Work",
    tabs: [{ title: "FreightFTE", host: "freightfte.com", page: "freightfte" }],
  },
];

const icon = {
  lock: '<svg viewBox="0 0 16 16" aria-hidden="true"><rect x="3.5" y="7" width="9" height="6.5" rx="1.5"/><path d="M5.5 7V5a2.5 2.5 0 0 1 5 0v2"/></svg>',
  sliders:
    '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3 4.5h10M3 11.5h10"/><circle cx="6" cy="4.5" r="1.6"/><circle cx="10.5" cy="11.5" r="1.6"/></svg>',
  search:
    '<svg viewBox="0 0 16 16" aria-hidden="true"><circle cx="7" cy="7" r="4.5"/><path d="m10.5 10.5 3 3"/></svg>',
};

function favicon(page: string): string {
  return `<img class="demo-favicon" src="/assets/screens/fav-${page}.png" width="16" height="16" alt="">`;
}

function tabList(space: DemoSpace, spaceIndex: number): string {
  const tabs = space.tabs
    .map(
      (tab, tabIndex) =>
        `<li><button type="button" class="demo-tab" data-space="${spaceIndex}" data-tab="${tabIndex}" data-page="${tab.page}" data-host="${escapeHtml(tab.host)}" aria-pressed="${spaceIndex === 0 && tabIndex === 0}">${favicon(tab.page)}<span>${escapeHtml(tab.title)}</span></button></li>`,
    )
    .join("");
  return `<div class="demo-space" data-space="${spaceIndex}"${spaceIndex === 0 ? "" : " hidden"}>
    <p class="demo-space-name"><span class="demo-space-dot"></span>${escapeHtml(space.name)}<em>${escapeHtml(space.profile)} profile</em></p>
    <ul class="demo-tabs">${tabs}</ul>
    <button type="button" class="demo-new-tab" data-launcher aria-haspopup="dialog" aria-controls="demo-launcher">${icon.search}<span>Find a tab</span></button>
  </div>`;
}

function pages(): string {
  return demoSpaces
    .flatMap((space, spaceIndex) =>
      space.tabs.map(
        (tab, tabIndex) =>
          `<img class="demo-page-image" data-space="${spaceIndex}" data-tab="${tabIndex}" src="/assets/screens/page-${tab.page}.webp" width="1600" height="1085" alt="${escapeHtml(`${tab.title} at ${tab.host}`)}" loading="lazy"${spaceIndex === 0 && tabIndex === 0 ? "" : " hidden"}>`,
      ),
    )
    .join("");
}

function closeButton(label: string): string {
  return `<button type="button" class="demo-close" aria-label="Close ${escapeHtml(label)}">
    <svg viewBox="0 0 16 16" aria-hidden="true"><path d="m4 4 8 8m0-8-8 8"/></svg>
  </button>`;
}

function siteControls(): string {
  const permissions = ["Camera", "Microphone", "Location", "Notifications"];
  return `<div class="demo-popover" id="demo-controls" role="dialog" aria-label="Site controls" aria-describedby="demo-host demo-site-status" hidden>
    <p class="demo-popover-host" id="demo-host" data-host>arcusis.com</p>
    <ul class="demo-permissions">${permissions.map((name) => `<li><span>${name}</span><button type="button" class="demo-switch" aria-pressed="false" aria-label="${name}"></button></li>`).join("")}</ul>
    <div class="demo-actions"><button type="button" data-reload>Reload</button><button type="button" data-clear-site-data>Clear Site Data</button></div>
    <p class="demo-site-status" id="demo-site-status" data-site-status role="status" tabindex="-1"></p>
    ${closeButton("site controls")}
  </div>`;
}

function launcher(): string {
  return `<div class="demo-launcher" id="demo-launcher" role="dialog" aria-label="${commandInterfaceName}" hidden>
    ${closeButton("tab search")}
    <label class="demo-launcher-field"><span class="demo-launcher-label" id="demo-search-label">Search open tabs</span>${icon.search}<input type="text" role="combobox" aria-autocomplete="list" aria-expanded="false" aria-controls="demo-results" autocomplete="off" spellcheck="false"></label>
    <ul class="demo-results" id="demo-results" role="listbox" aria-labelledby="demo-search-label"></ul>
    <p class="demo-empty" data-no-matches role="status" hidden>No matching open tabs. Try another title or site.</p>
  </div>`;
}

export function ShaarDemo(): string {
  const dots = demoSpaces
    .map(
      (space, index) =>
        `<button type="button" class="demo-dot" data-space="${index}" data-color="${space.color}" aria-label="Switch to the ${escapeHtml(space.name)} Space" aria-pressed="${index === 0}"><span>${escapeHtml(space.name)}</span></button>`,
    )
    .join("");
  return `<div class="demo" data-demo data-color="green">
    <div class="demo-window">
      <div class="demo-sidebar" role="group" aria-label="Tabs and Spaces" inert>
        <div class="demo-sidebar-top"><span class="demo-lights" aria-hidden="true"><i></i><i></i><i></i></span></div>
        ${demoSpaces.map(tabList).join("")}
        <div class="demo-dots">${dots}</div>
      </div>
      <div class="demo-main">
        <div class="demo-toolbar" inert>
          <button type="button" class="demo-address" data-launcher aria-haspopup="dialog" aria-controls="demo-launcher">${icon.lock}<span data-host>arcusis.com</span></button>
          <button type="button" class="demo-icon demo-controls-button" data-controls aria-label="Site controls" aria-controls="demo-controls" aria-expanded="false" aria-haspopup="dialog">${icon.sliders}</button>
        </div>
        <div class="demo-page" aria-live="polite" aria-atomic="true">${pages()}</div>
        ${launcher()}${siteControls()}
      </div>
    </div>
    <p class="demo-hint" hidden>Interactive preview with captured pages. Select a tab or use the address bar to search with ${commandInterfaceName}.</p>
    <noscript><p class="demo-hint">Arcusis in the Work Space. Enable JavaScript to switch Spaces and search open tabs.</p></noscript>
  </div>`;
}
