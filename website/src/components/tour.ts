// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { commandInterfaceName } from "../content";
import { escapeHtml } from "../html";

interface TourShot {
  file: string;
  width: number;
  height: number;
  alt: string;
}

interface TourShortcut {
  keys: string;
  label: string;
}

interface TourFeature {
  id: string;
  tabLabel: string;
  title: string;
  description: string;
  shortcuts?: TourShortcut[];
  shot: TourShot;
}

interface TourCard {
  id: string;
  tabLabel: string;
  shape: "sheet" | "strip";
  title: string;
  description: string;
  shot: TourShot;
}

// Bitmap width and height are the 2x capture. The page renders them at half
// that size so the pixels stay sharp. Each file is a distinct capture.
export const tourFeatures: TourFeature[] = [
  {
    id: "spaces",
    tabLabel: "Spaces & routing",
    title: "Keep each project in its own sidebar",
    description:
      "Give each Space a color and icon, then pin tabs and organize folders inside it. When you open a link from another app, a Mini window can use account and site hints to choose a Space.",
    shot: {
      file: "spaces.webp",
      width: 2880,
      height: 1800,
      alt: "Three Spaces in Shaar side by side, each with its own color, icon, folder and tabs",
    },
  },
  {
    id: "profiles",
    tabLabel: "Isolated profiles",
    title: "Profiles keep accounts apart",
    description:
      "Each profile keeps its own cookies, sign-ins, history and extension data. Connect a Google, Microsoft or Apple account to share its sign-in across the Spaces that use that profile.",
    shot: {
      file: "profiles.webp",
      width: 1800,
      height: 1010,
      alt: "Shaar Settings showing the Work profile, with three Spaces, and separate Home and Studio profiles",
    },
  },
  {
    id: "launcher",
    tabLabel: `${commandInterfaceName} & clean links`,
    title: `${commandInterfaceName} is one shortcut away`,
    description:
      "Search open tabs, history, bookmarks and browser commands from one bar. Copy a link without known tracking tags while keeping details like YouTube timestamps.",
    shortcuts: [
      { keys: "⌘T", label: `Open ${commandInterfaceName} launcher` },
      { keys: "⇧⌘C", label: "Copy a clean link" },
      { keys: "⌥⇧⌘C", label: "Copy element context for AI" },
    ],
    shot: {
      file: "command-t.webp",
      width: 2880,
      height: 1800,
      alt: `${commandInterfaceName} searching for shaar across Favorites, open tabs and history on arcusis.com`,
    },
  },
  {
    id: "extensions",
    tabLabel: "Extensions & passkeys",
    title: "Keep extensions beside the page",
    description:
      "Chrome Web Store extensions open in a side drawer that stays put when you switch apps. Use an extension in all profiles to have it, and its sign-in, in each of them. Bitwarden can open its own passkey prompt.",
    shot: {
      file: "extensions.webp",
      width: 2880,
      height: 1800,
      alt: "The Extensions panel of Shaar over arcusis.com, with the icons of Bitwarden, Privacy Badger, Raindrop.io and uBlock Origin Lite",
    },
  },
  {
    id: "hebrew",
    tabLabel: "Hebrew & RTL",
    title: "At home in Hebrew",
    description:
      "The window, sidebar, settings, and native sheets mirror cleanly for right-to-left layouts. Letter shortcuts resolve against your ASCII-capable layout so ⌘C, ⌘V, ⌘T, and ⌘L keep working while typing in Hebrew.",
    shot: {
      file: "hebrew-window.webp",
      width: 2880,
      height: 1800,
      alt: "Shaar in Hebrew, with the sidebar on the right, showing the Hebrew page of arcusis.com",
    },
  },
  {
    id: "private",
    tabLabel: "Private sessions",
    title: "Private windows share a temporary session",
    description:
      "Private windows for the same profile share temporary site data, separate from regular browsing. Closing the last one ends that session. Files you download stay on your Mac.",
    shot: {
      file: "private-window-light.webp",
      width: 2200,
      height: 1440,
      alt: "Shaar private window on its start page, which says when saved data is erased and lists the protections",
    },
  },
  {
    id: "https-first",
    tabLabel: "HTTPS-first",
    title: "A safer route comes first",
    description:
      "Shaar tries HTTPS before loading an unencrypted public page and pauses with a clear warning before continuing over plain HTTP.",
    shot: {
      file: "https-first-warning.webp",
      width: 2444,
      height: 1820,
      alt: "Shaar warning that trackertest.org does not support a secure connection, with Continue to site and Go back",
    },
  },
  {
    id: "sleeping-tabs",
    tabLabel: "Sleeping tabs & media",
    title: "Let idle tabs sleep",
    description:
      "Set a timeout in General settings and choose sites to keep awake. Shaar skips pinned tabs, playing media and calls. Videos support native fullscreen and automatic Picture-in-Picture.",
    shot: {
      file: "sleeping-tabs-settings.webp",
      width: 1800,
      height: 1464,
      alt: "Shaar Settings, General, with sleeping tabs and On startup set to Restore windows and tabs",
    },
  },
];

export const tourCards: TourCard[] = [
  {
    id: "permissions",
    tabLabel: "Permissions",
    shape: "sheet",
    title: "Choose what a site can access",
    description:
      "Review camera, microphone and location requests together. Shaar remembers your choices for each profile.",
    shot: {
      file: "permission-camera-mic-location.webp",
      width: 880,
      height: 734,
      alt: "Shaar permission prompt asking to allow camera, microphone and location for arcusis.com",
    },
  },
  {
    id: "extension-consent",
    tabLabel: "Extensions",
    shape: "sheet",
    title: "Review extension access",
    description:
      "Review the permissions an extension requests before installing it from the Chrome Web Store.",
    shot: {
      file: "web-store-bitwarden-consent.webp",
      width: 872,
      height: 670,
      alt: "Shaar consent sheet for adding Bitwarden Password Manager from the Chrome Web Store to the Work profile",
    },
  },
  {
    id: "site-controls",
    tabLabel: "Site controls",
    shape: "sheet",
    title: "Change settings for one site",
    description:
      "Check a site’s connection, change its permissions or clear its data without affecting other sites.",
    shot: {
      file: "site-controls.webp",
      width: 636,
      height: 1408,
      alt: "Shaar site controls for arcusis.com, with permissions, connection security and reload commands",
    },
  },
  {
    id: "video",
    tabLabel: "Picture-in-Picture",
    shape: "sheet",
    title: "Keep a video in view",
    description:
      "When you leave a tab, a video or an active Google Meet or Microsoft Teams call can move into a floating window.",
    shot: {
      file: "picture-in-picture.webp",
      width: 712,
      height: 400,
      alt: "Shaar picture-in-picture controls, with pause, ten-second skip and close",
    },
  },
  {
    id: "basic-auth",
    tabLabel: "Sign-in",
    shape: "sheet",
    title: "HTTP Basic sign-in",
    description: "The sign-in sheet shows which site is asking for your username and password.",
    shot: {
      file: "basic-auth.webp",
      width: 812,
      height: 489,
      alt: "Shaar sign-in sheet asking for a username and password for arcusis.com, realm Members",
    },
  },
  {
    id: "protocols",
    tabLabel: "App links",
    shape: "sheet",
    title: "Confirm before opening an app",
    description: "When a link opens Mail or another app, Shaar asks before handing it over.",
    shot: {
      file: "protocol-handler.webp",
      width: 832,
      height: 620,
      alt: "Shaar consent sheet asking whether to open one mailto link from arcusis.com in Mail",
    },
  },
  {
    id: "devices",
    tabLabel: "Bluetooth",
    shape: "sheet",
    title: "Choose a Bluetooth device",
    description:
      "Bluetooth requests open a native chooser and explain when macOS has not granted access yet.",
    shot: {
      file: "device-chooser-bluetooth.webp",
      width: 832,
      height: 436,
      alt: "Shaar Bluetooth device sheet for arcusis.com, explaining that macOS has not allowed Bluetooth for Shaar",
    },
  },
  {
    id: "stop-loading",
    tabLabel: "Stop",
    shape: "strip",
    title: "Stop loading anytime",
    description: "Click Stop or press Command–period to stop loading a page and keep the tab open.",
    shot: {
      file: "stop-loading.webp",
      width: 680,
      height: 115,
      alt: "Shaar toolbar showing the Back, Forward and Stop buttons",
    },
  },
  {
    id: "downloads",
    tabLabel: "Downloads",
    shape: "strip",
    title: "Downloads drawer",
    description: "Track download progress in place, then open the file or reveal it in Finder.",
    shot: {
      file: "downloads-light.webp",
      width: 427,
      height: 130,
      alt: "An earlier Shaar disk image downloading in the Downloads drawer",
    },
  },
  {
    id: "dialogs",
    tabLabel: "Dialogs",
    shape: "strip",
    title: "Native web dialogs",
    description: "Alerts and prompts show the site that sent them in a native Mac sheet.",
    shot: {
      file: "javascript-dialog.webp",
      width: 808,
      height: 295,
      alt: "A welcome alert from arcusis.com for an earlier release of Shaar",
    },
  },
];

function shotImage(shot: TourShot): string {
  const width = Math.round(shot.width / 2);
  const height = Math.round(shot.height / 2);
  return `<img src="/assets/screens/${shot.file}" width="${width}" height="${height}" loading="lazy" decoding="async" alt="${escapeHtml(shot.alt)}">`;
}

function workbenchTab(item: TourFeature, index: number): string {
  const selected = index === 0;
  const num = String(index + 1).padStart(2, "0");
  return `<button type="button" class="workbench-tab" role="tab" id="tab-${item.id}" aria-controls="${item.id}" aria-selected="${selected ? "true" : "false"}" tabindex="${selected ? "0" : "-1"}" data-workbench-tab="${item.id}"><span class="workbench-index mono" aria-hidden="true">${num}</span><span class="workbench-label">${escapeHtml(item.tabLabel)}</span></button>`;
}

function workbenchPanel(item: TourFeature): string {
  const shortcuts = item.shortcuts?.length
    ? `<dl class="workbench-shortcuts">${item.shortcuts
        .map(
          (entry) =>
            `<div class="workbench-shortcut-row"><dt><kbd>${escapeHtml(entry.keys)}</kbd></dt><dd>${escapeHtml(entry.label)}</dd></div>`,
        )
        .join("")}</dl>`
    : "";
  return `<article class="workbench-panel" role="tabpanel" id="${item.id}" aria-labelledby="${item.id}-title" tabindex="0" data-workbench-panel="${item.id}">
    <figure class="workbench-shot"><a href="/assets/screens/${item.shot.file}" aria-label="View full size. ${escapeHtml(item.shot.alt)}">${shotImage(item.shot)}</a></figure>
    <div class="workbench-copy">
      <div class="workbench-copy-main">
        <h3 id="${item.id}-title">${escapeHtml(item.title)}</h3>
        <p class="workbench-description">${escapeHtml(item.description)}</p>
      </div>
      ${shortcuts}
    </div>
  </article>`;
}

function craftTab(item: TourCard, index: number): string {
  const selected = index === 0;
  return `<button type="button" class="craft-tab" role="tab" id="craft-tab-${item.id}" aria-controls="${item.id}" aria-selected="${selected ? "true" : "false"}" tabindex="${selected ? "0" : "-1"}" data-craft-tab="${item.id}"><span class="craft-tab-title">${escapeHtml(item.tabLabel)}</span></button>`;
}

function craftPanel(item: TourCard): string {
  return `<article class="craft-panel craft-panel--${item.shape}" role="tabpanel" id="${item.id}" aria-labelledby="${item.id}-title" tabindex="0" data-craft-panel="${item.id}">
    <figure class="craft-figure"><div class="craft-shot craft-shot--${item.shape}"><a href="/assets/screens/${item.shot.file}" aria-label="View full size. ${escapeHtml(item.shot.alt)}">${shotImage(item.shot)}</a></div></figure>
    <div class="craft-copy">
      <h3 id="${item.id}-title">${escapeHtml(item.title)}</h3>
      <p>${escapeHtml(item.description)}</p>${item.id === "downloads" || item.id === "dialogs" ? "<small>Screenshot from an earlier release.</small>" : ""}
    </div>
  </article>`;
}

function tabSelector(kind: "workbench" | "craft", tabs: string): string {
  const features = kind === "workbench";
  return `<div class="tour-selector">
    <div class="${kind}-tabs" role="tablist" aria-label="${features ? "Shaar capabilities" : "Native macOS details"}">${tabs}</div>
    <button class="tour-next" type="button" hidden aria-label="${features ? "Next feature" : "Next Mac control"}">
      <svg viewBox="0 0 20 20" width="20" height="20" aria-hidden="true"><path d="m7 4 6 6-6 6" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"/></svg>
    </button>
  </div>`;
}

export function FeatureTour(): string {
  return `<section class="workbench-band" aria-labelledby="workbench-title">
    <div class="workbench-inner wrap">
      <div class="workbench-head">
        <h2 id="workbench-title">Inside Shaar.</h2>
        <p class="workbench-hint">Choose a feature or use the arrow keys.</p>
      </div>
      <div class="workbench" data-workbench>
        ${tabSelector("workbench", tourFeatures.map(workbenchTab).join(""))}
        <div class="workbench-stage">
          ${tourFeatures.map(workbenchPanel).join("")}
        </div>
      </div>
    </div>
  </section>
  <section class="craft-band" aria-labelledby="craft-title">
    <div class="craft-inner wrap">
      <div class="craft-head">
        <h2 id="craft-title">Native Mac controls.</h2>
        <p>See how Shaar handles permissions, downloads and dialogs with AppKit and SwiftUI.</p>
      </div>
      <div class="craft-inspector" data-craft-inspector>
        ${tabSelector("craft", tourCards.map(craftTab).join(""))}
        <div class="craft-stage">
          ${tourCards.map(craftPanel).join("")}
        </div>
      </div>
    </div>
  </section>`;
}
