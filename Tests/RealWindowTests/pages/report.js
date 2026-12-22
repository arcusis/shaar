// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every test page tells the loopback server what it sees. Nothing here drives the page: real
// mouse and keyboard events do.
const pageName = new URLSearchParams(location.search).get('name') || document.title;

function box(element) {
  const { x, y, width, height } = element.getBoundingClientRect();
  return { x, y, width, height };
}

// Every report carries these counts, so an event is known even when its own report gets lost.
// They are kept on `report`, and everything here is a const in a block: a page that uses one of these
// names for itself would not run at all, and even a function in a block is known to the whole page.
{
  const counted = report.counted = {};
  const count = event => { counted[event.type] = (counted[event.type] || 0) + 1; };
  for (const type of ['pointerdown', 'pointerup', 'pointercancel', 'click']) {
    addEventListener(type, count, { capture: true, passive: true });
  }
  // Without capture only those of the window itself arrive, not those of the elements in it.
  for (const type of ['blur', 'focus']) addEventListener(type, count);
}

function pageState(includeBoxes = true) {
  const video = document.querySelector('video');
  const state = {
    fullscreen: document.fullscreenElement
      ? document.fullscreenElement.id || document.fullscreenElement.localName : null,
    pictureInPicture: Boolean(document.pictureInPictureElement),
    innerWidth, innerHeight, outerWidth, outerHeight,
    screenWidth: screen.width, screenHeight: screen.height,
    focused: document.hasFocus(),
    focus: document.activeElement && (document.activeElement.id || document.activeElement.localName),
    hidden: document.hidden, userActive: navigator.userActivation.isActive,
    counted: { ...report.counted },
    video: video && {
      paused: video.paused, muted: video.muted, volume: video.volume, time: video.currentTime,
      duration: video.duration, seeking: video.seeking, readyState: video.readyState,
      error: video.error && video.error.message,
      frames: video.webkitDecodedFrameCount, audioBytes: video.webkitAudioDecodedByteCount,
    },
  };
  if (includeBoxes) {
    state.boxes = Object.fromEntries([...document.querySelectorAll('[id]')].map(e => [e.id, box(e)]));
  }
  return state;
}

function report(event, data = {}) {
  const body = JSON.stringify({
    page: pageName, event, data, at: Date.now() / 1000, state: pageState(event !== 'mousemove'),
  });
  return fetch('/report', { method: 'POST', body, keepalive: event === 'pagehide' }).catch(() => {});
}

for (const type of ['mousemove', 'mousedown', 'mouseup', 'click', 'dblclick']) {
  addEventListener(type, event => report(type, {
    x: event.clientX, y: event.clientY, trusted: event.isTrusted, target: event.target.id || event.target.localName,
  }), { capture: true, passive: true });
}
addEventListener('keydown', event => report('keydown', { key: event.key, trusted: event.isTrusted }), true);
addEventListener('resize', () => report('resize'));
addEventListener('pagehide', () => report('pagehide'));
addEventListener('error', event => report('error', { message: event.message }));
addEventListener('unhandledrejection', event => report('error', { message: String(event.reason) }));
document.addEventListener('visibilitychange', () => report('visibilitychange'));
document.addEventListener('fullscreenchange', () => report('fullscreenchange'));
document.addEventListener('fullscreenerror', () => report('fullscreenerror'));
for (const type of ['enterpictureinpicture', 'leavepictureinpicture', 'playing', 'pause', 'seeking', 'seeked', 'waiting']) {
  document.addEventListener(type, () => report(type), true);
}
addEventListener('load', () => report('load'));
setInterval(() => report('state'), 250);
