// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { commandInterfaceName, release } from "../content";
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
  eyebrow: string;
  title: string;
  description: string;
  shortcuts?: TourShortcut[];
  shot: TourShot;
}

interface TourCard {
  id: string;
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
    eyebrow: "Spaces & routing",
    title: "A Space for every part of your day",
    description:
      "Keep tabs, pinned pages, and folders inside a colored Space with its own monochrome vector icon. External CLI, MCP, and OAuth links route into a lightweight Mini window matched to the right Space and profile.",
    shot: {
      file: "spaces.webp",
      width: 2880,
      height: 1920,
      alt: "Shaar in the Hasbara Space on hasbara.co.il, with the sidebar open",
    },
  },
  {
    id: "profiles",
    tabLabel: "Isolated profiles",
    eyebrow: "Isolated profiles",
    title: "Profiles keep accounts apart",
    description:
      "Cookies, website sign-ins, history, downloads, and extension storage stay isolated per profile. Connect Google, Microsoft (personal or Business / Entra ID), or Apple accounts during setup so Spaces stay signed in where they belong.",
    shot: {
      file: "profiles.webp",
      width: 1800,
      height: 1464,
      alt: "Shaar Settings showing the Work profile, with three Spaces, and a separate Personal profile",
    },
  },
  {
    id: "launcher",
    tabLabel: `${commandInterfaceName} & clean links`,
    eyebrow: `${commandInterfaceName} & clean links`,
    title: `${commandInterfaceName} is one shortcut away`,
    description:
      "Search open tabs, history, bookmarks, and browser actions from one bar. Copy tracking-free URLs with one chord, or capture structured element context for AI.",
    shortcuts: [
      { keys: "⌘T", label: `Open ${commandInterfaceName} launcher` },
      { keys: "⇧⌘C", label: "Copy clean URL without trackers" },
      { keys: "⌥⇧⌘C", label: "Copy element context for AI" },
    ],
    shot: {
      file: "command-t.webp",
      width: 2880,
      height: 1920,
      alt: `${commandInterfaceName} searching for freight across open tabs, history and Spaces on arcusis.com`,
    },
  },
  {
    id: "extensions",
    tabLabel: "Extensions & passkeys",
    eyebrow: "Global Extensions & passkeys",
    title: "Install once, dock beside your work",
    description:
      "Chrome Web Store extensions sync across regular profiles with isolated per-profile storage. Popups open in a docked right-hand side drawer, while Bitwarden and Apple Passkeys run free of Chromium password bubbles.",
    shot: {
      file: "extensions.webp",
      width: 2880,
      height: 1920,
      alt: "Shaar window with Chrome Web Store extensions including Dark Reader and Bitwarden in the Work profile",
    },
  },
  {
    id: "hebrew",
    tabLabel: "Hebrew & RTL",
    eyebrow: "Hebrew & RTL",
    title: "At home in Hebrew",
    description:
      "The window, sidebar, settings, and native sheets mirror cleanly for right-to-left layouts. Letter shortcuts resolve against your ASCII-capable layout so ⌘C, ⌘V, ⌘T, and ⌘L keep working while typing in Hebrew.",
    shot: {
      file: "hebrew-window.webp",
      width: 2880,
      height: 1920,
      alt: "Shaar in Hebrew, with the sidebar on the right, showing arcusis.com",
    },
  },
  {
    id: "private",
    tabLabel: "Private sessions",
    eyebrow: "Private sessions",
    title: "A private window has its own session",
    description:
      "Private windows isolate cookies, history, cache, and site permissions from normal browsing. Close the window to end that session cleanly.",
    shot: {
      file: "private-window-light.webp",
      width: 2200,
      height: 1440,
      alt: "Shaar private window on its start page, with private protections listed",
    },
  },
  {
    id: "https-first",
    tabLabel: "HTTPS-first",
    eyebrow: "HTTPS-first",
    title: "A safer route comes first",
    description:
      "Shaar tries HTTPS before loading an unencrypted public page and pauses with a clear warning before continuing over plain HTTP.",
    shot: {
      file: "https-first-warning.webp",
      width: 2880,
      height: 1920,
      alt: "Shaar warning that trackertest.org does not support a secure connection, with Continue to site and Go back",
    },
  },
  {
    id: "sleeping-tabs",
    tabLabel: "Sleeping tabs & media",
    eyebrow: "Media, meetings & performance",
    title: "Quiet tabs sleep. Calls stay smooth.",
    description:
      "Configure per-profile sleep timers and always-awake site lists while active, pinned, and playing tabs stay live. Widevine DRM, native edge-to-edge fullscreen video, and multi-screen Auto-PiP keep streaming and Meet or Teams calls effortless.",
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
    id: "extension-consent",
    shape: "sheet",
    title: "Explicit extension consent",
    description:
      "Chrome Web Store installs show requested permissions in a native sheet before joining your profiles.",
    shot: {
      file: "web-store-bitwarden-consent.webp",
      width: 872,
      height: 670,
      alt: "Shaar consent sheet for adding Bitwarden Password Manager from the Chrome Web Store to the Work profile",
    },
  },
  {
    id: "site-controls",
    shape: "sheet",
    title: "Per-site controls in reach",
    description:
      "Inspect HTTPS status, toggle camera, mic, location, and auto-PiP, or clear data for one origin.",
    shot: {
      file: "site-controls.webp",
      width: 2880,
      height: 1920,
      alt: "Shaar site controls popover on https://arcusis.com showing connection security and site permissions",
    },
  },
  {
    id: "video",
    shape: "sheet",
    title: "Smart Picture-in-Picture",
    description:
      "Playing videos and active Google Meet or Microsoft Teams calls float out when you leave the tab, without interrupting multi-monitor work.",
    shot: {
      file: "picture-in-picture.webp",
      width: 712,
      height: 400,
      alt: "Shaar picture-in-picture controls, with pause, ten-second skip and close",
    },
  },
  {
    id: "permissions",
    shape: "sheet",
    title: "Sticky site permissions",
    description:
      "Camera, microphone, and location requests use one clear sheet and remember your choice per profile.",
    shot: {
      file: "permission-camera-mic-location.webp",
      width: 832,
      height: 683,
      alt: "Shaar permission prompt asking to allow camera, microphone and location for arcusis.com",
    },
  },
  {
    id: "basic-auth",
    shape: "sheet",
    title: "HTTP Basic sign-in",
    description:
      "Protected origins open a native username and password sheet tied to the requesting realm.",
    shot: {
      file: "basic-auth.webp",
      width: 812,
      height: 489,
      alt: "Shaar sign-in sheet asking for a username and password for arcusis.com, realm Members",
    },
  },
  {
    id: "protocols",
    shape: "sheet",
    title: "App links with consent",
    description:
      "A website asking to hand off a mailto or custom protocol link gets an explicit confirmation first.",
    shot: {
      file: "protocol-handler.webp",
      width: 832,
      height: 620,
      alt: "Shaar consent sheet asking whether to open one mailto link from arcusis.com in Mail",
    },
  },
  {
    id: "devices",
    shape: "sheet",
    title: "Device chooser sheets",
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
    shape: "strip",
    title: "Stop loading anytime",
    description: "Halt a slow page from the toolbar or with ⌘. without closing its tab.",
    shot: {
      file: "stop-loading.webp",
      width: 680,
      height: 115,
      alt: "Shaar toolbar with Back, Forward and Stop while arcusis.com is loading in the Work Space",
    },
  },
  {
    id: "downloads",
    shape: "strip",
    title: "Downloads drawer",
    description: "Track download progress in place, then open the file or reveal it in Finder.",
    shot: {
      file: "downloads-light.webp",
      width: 427,
      height: 130,
      alt: "Shaar Downloads row showing a Shaar disk image while it is downloading",
    },
  },
  {
    id: "dialogs",
    shape: "strip",
    title: "Native web dialogs",
    description:
      "JavaScript alert, confirm, and prompt dialogs render as native Shaar sheets with site favicons.",
    shot: {
      file: "javascript-dialog.webp",
      width: 808,
      height: 295,
      alt: "Shaar JavaScript alert sheet from arcusis.com",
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
    <figure class="workbench-shot">${shotImage(item.shot)}</figure>
    <div class="workbench-copy">
      <div class="workbench-copy-main">
        <p class="workbench-eyebrow mono">${escapeHtml(item.eyebrow)}</p>
        <h3 id="${item.id}-title">${escapeHtml(item.title)}</h3>
        <p class="workbench-description">${escapeHtml(item.description)}</p>
      </div>
      ${shortcuts}
    </div>
  </article>`;
}

function craftTab(item: TourCard, index: number): string {
  const selected = index === 0;
  const kind = item.shape === "strip" ? "Toolbar" : "Sheet";
  return `<button type="button" class="craft-tab" role="tab" id="craft-tab-${item.id}" aria-controls="${item.id}" aria-selected="${selected ? "true" : "false"}" tabindex="${selected ? "0" : "-1"}" data-craft-tab="${item.id}"><span class="craft-tab-title">${escapeHtml(item.title)}</span><span class="craft-tab-kind mono">${kind}</span></button>`;
}

function craftPanel(item: TourCard): string {
  return `<article class="craft-panel craft-panel--${item.shape}" role="tabpanel" id="${item.id}" aria-labelledby="${item.id}-title" tabindex="0" data-craft-panel="${item.id}">
    <figure class="craft-figure"><div class="craft-shot craft-shot--${item.shape}">${shotImage(item.shot)}</div></figure>
    <div class="craft-copy">
      <h3 id="${item.id}-title">${escapeHtml(item.title)}</h3>
      <p>${escapeHtml(item.description)}</p>
    </div>
  </article>`;
}

export function FeatureTour(): string {
  return `<section class="workbench-band" aria-labelledby="workbench-title">
    <div class="workbench-inner">
      <div class="workbench-head">
        <div>
          <p class="mono workbench-kicker">SHAAR ${release.version} · ARCHITECTURE</p>
          <h2 id="workbench-title">Chromium underneath. Native Mac everywhere you look.</h2>
        </div>
        <p class="workbench-hint mono">Select a chapter · ← → keys</p>
      </div>
      <div class="workbench" data-workbench>
        <div class="workbench-tabs" role="tablist" aria-label="Shaar capabilities">
          ${tourFeatures.map(workbenchTab).join("")}
        </div>
        <div class="workbench-stage">
          ${tourFeatures.map(workbenchPanel).join("")}
        </div>
      </div>
    </div>
  </section>
  <section class="craft-band" aria-labelledby="craft-title">
    <div class="craft-inner">
      <div class="craft-head">
        <div>
          <p class="mono craft-kicker">NATIVE MACOS CRAFT</p>
          <h2 id="craft-title">Every sheet, prompt, and toolbar detail</h2>
        </div>
        <p>AppKit and SwiftUI handle the consent sheets, downloads, permissions, and dialogs around Chromium.</p>
      </div>
      <div class="craft-inspector" data-craft-inspector>
        <div class="craft-tabs" role="tablist" aria-label="Native macOS details">
          ${tourCards.map(craftTab).join("")}
        </div>
        <div class="craft-stage">
          ${tourCards.map(craftPanel).join("")}
        </div>
      </div>
    </div>
  </section>`;
}
