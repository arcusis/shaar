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

interface TourFeature {
  id: string;
  eyebrow: string;
  layout: "wide" | "split" | "split-reverse";
  title: string;
  description: string;
  highlights?: string[];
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
    eyebrow: "Spaces & routing",
    layout: "wide",
    title: "A Space for every part of your day",
    description:
      "Keep tabs, pinned pages, and folders inside a colored Space with its own monochrome vector icon. External CLI, MCP, and OAuth links route into a lightweight Mini window matched to the right Space and profile.",
    highlights: ["Pinned pages & folders", "Smart Mini window routing", "Custom monochrome icons"],
    shot: {
      file: "spaces.webp",
      width: 2880,
      height: 1920,
      alt: "Shaar in the Hasbara Space on hasbara.co.il, with the sidebar open",
    },
  },
  {
    id: "profiles",
    eyebrow: "Isolated profiles",
    layout: "split",
    title: "Profiles keep accounts apart",
    description:
      "Cookies, website sign-ins, history, downloads, and extension storage stay isolated per profile. Connect Google, Microsoft (personal or Business / Entra ID), or Apple accounts during setup so Spaces stay signed in where they belong.",
    highlights: ["Separate cookie & storage jars", "Google, Microsoft & Apple onboarding"],
    shot: {
      file: "profiles.webp",
      width: 1800,
      height: 1464,
      alt: "Shaar Settings showing the Work profile, with three Spaces, and a separate Personal profile",
    },
  },
  {
    id: "launcher",
    eyebrow: `${commandInterfaceName} & clean links`,
    layout: "split-reverse",
    title: `${commandInterfaceName} is one shortcut away`,
    description:
      "Press ⌘T to search open tabs, history, bookmarks, and browser actions from one bar. Copy tracking-free URLs with ⇧⌘C, capture structured page context for AI with ⌥⇧⌘C, and open background tabs with ⌘+Click.",
    highlights: ["⌘T Nativ launcher", "⇧⌘C Copy Clean URL", "⌥⇧⌘C Copy for AI"],
    shot: {
      file: "command-t.webp",
      width: 2880,
      height: 1920,
      alt: `${commandInterfaceName} searching for freight across open tabs, history and Spaces on arcusis.com`,
    },
  },
  {
    id: "extensions",
    eyebrow: "Global Extensions & passkeys",
    layout: "split",
    title: "Install once, dock beside your work",
    description:
      "Chrome Web Store extensions sync across your regular profiles automatically with isolated per-profile storage and settings toggles. Popups open in a docked right-hand side drawer that stays open across app switches, and Bitwarden and Apple Passkeys run free of Chromium password bubbles.",
    highlights: [
      "Global Extensions across profiles",
      "Docked right-hand drawer",
      "Bitwarden & Apple Passkeys",
    ],
    shot: {
      file: "extensions.webp",
      width: 2880,
      height: 1920,
      alt: "Shaar window with Chrome Web Store extensions including Dark Reader and Bitwarden in the Work profile",
    },
  },
  {
    id: "hebrew",
    eyebrow: "Hebrew & RTL",
    layout: "wide",
    title: "At home in Hebrew",
    description:
      "Shaar mirrors cleanly for Hebrew and right-to-left layouts across the window, sidebar, settings, and native sheets. Letter shortcuts resolve against your ASCII-capable layout, so ⌘C, ⌘V, ⌘T, and ⌘L keep working while typing in Hebrew.",
    highlights: ["Full RTL sidebar & sheets", "ASCII-aware keyboard shortcuts"],
    shot: {
      file: "hebrew-window.webp",
      width: 2880,
      height: 1920,
      alt: "Shaar in Hebrew, with the sidebar on the right, showing arcusis.com",
    },
  },
  {
    id: "private",
    eyebrow: "Private sessions",
    layout: "split",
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
    eyebrow: "HTTPS-first",
    layout: "split-reverse",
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
    eyebrow: "Media, meetings & performance",
    layout: "split",
    title: "Quiet tabs sleep. Calls and video stay smooth.",
    description:
      "Configure per-profile sleep timers and always-awake site lists while active, pinned, and playing tabs stay live. Authenticated Widevine DRM, native edge-to-edge HTML5 fullscreen video, and multi-screen Auto-PiP keep streaming and Meet or Teams calls effortless.",
    highlights: [
      "Per-profile sleeping tabs",
      "Widevine DRM & native fullscreen",
      "Auto-PiP for video & Meet/Teams",
    ],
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

function feature(item: TourFeature, index: number): string {
  const count = String(index + 1).padStart(2, "0");
  const total = String(tourFeatures.length).padStart(2, "0");
  const pills = item.highlights?.length
    ? `<ul class="tour-highlights">${item.highlights.map((label) => `<li class="mono">${escapeHtml(label)}</li>`).join("")}</ul>`
    : "";
  return `<article class="tour-feature tour-feature--${item.layout}" id="${item.id}" aria-labelledby="${item.id}-title" data-tour-feature>
    <div class="tour-copy">
      <div class="tour-eyebrow mono"><span class="tour-count">${count} <span aria-hidden="true">/</span> ${total}</span><span>${escapeHtml(item.eyebrow)}</span></div>
      <h3 id="${item.id}-title">${escapeHtml(item.title)}</h3>
      <p class="tour-description">${escapeHtml(item.description)}</p>
      ${pills}
    </div>
    <figure class="tour-image">${shotImage(item.shot)}<figcaption class="mono">Shaar ${release.version}</figcaption></figure>
  </article>`;
}

function card(item: TourCard): string {
  return `<article class="tour-card tour-card--${item.shape}" id="${item.id}" aria-labelledby="${item.id}-title">
    <figure><div class="tour-shot tour-shot--${item.shape}">${shotImage(item.shot)}</div><figcaption class="mono">Shaar ${release.version}</figcaption></figure>
    <div class="tour-card-copy"><h3 id="${item.id}-title">${escapeHtml(item.title)}</h3><p>${escapeHtml(item.description)}</p></div>
  </article>`;
}

export function FeatureTour(): string {
  const sheets = tourCards.filter((item) => item.shape === "sheet");
  const strips = tourCards.filter((item) => item.shape === "strip");
  return `<section class="tour" aria-labelledby="tour-title">
    <div class="tour-intro">
      <p class="mono tour-kicker">SHAAR ${release.version}</p>
      <h2 id="tour-title">Built for how you work\nacross the web.</h2>
      <p>Eight architectural pillars of the native Mac app, followed by the sheets and controls that sit beside them. Every frame below is a real Shaar capture.</p>
    </div>
    <div class="tour-list">${tourFeatures.map(feature).join("")}</div>
    <section class="tour-more" aria-labelledby="tour-more-title">
      <div class="tour-more-head">
        <p class="mono tour-kicker">NATIVE MACOS CRAFT</p>
        <h3 id="tour-more-title">Every sheet, prompt, and toolbar detail</h3>
        <p>Chromium renders the web; AppKit and SwiftUI handle the consent sheets, downloads, permissions, and dialogs around it.</p>
      </div>
      <div class="tour-grid">${sheets.map(card).join("")}</div>
      <div class="tour-strip-grid">${strips.map(card).join("")}</div>
    </section>
  </section>`;
}
