// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Brings the page forward when its notification is clicked, as chat and mail sites do.
const report = (event, data = {}) => fetch('/report', {
  method: 'POST', body: JSON.stringify({ page: 'worker', event, data, state: {} }),
});

addEventListener('install', () => skipWaiting());
addEventListener('activate', event => event.waitUntil(clients.claim()));
addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil((async () => {
    const pages = await clients.matchAll({ type: 'window', includeUncontrolled: true });
    const page = pages.find(item => item.url.includes('name=worker-sender'));
    await report('worker-note-click', { pages: page ? 1 : 0 });
    try {
      await page.focus();
      await report('focused');
    } catch (error) {
      await report('focus-failed', { message: String(error) });
    }
  })());
});
